import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/config/supabase_config.dart';
import '../../domain/repositories/i_auth_repository.dart';

class SupabaseAuthRepository implements IAuthRepository {
  static Future<void>? _googleSignInInitialization;
  static const String _keyUserId = 'supabase_auth_user_id';
  static const String _keySessionToken = 'supabase_auth_session_token';
  static const String _keyPhoneNumber = 'supabase_auth_phone_number';
  static const String _keyEmail = 'supabase_auth_email';
  static const String _keyUserName = 'supabase_auth_user_name';

  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static bool isValidUuid(String? id) {
    if (id == null) return false;
    return _uuidRegex.hasMatch(id);
  }

  static bool isValidJwt(String? token) {
    if (token == null || token.isEmpty) return false;
    final parts = token.split('.');
    return parts.length == 3 && parts.every((p) => p.isNotEmpty);
  }

  final SupabaseClient? _client;
  final SharedPreferences? _prefs;
  final GoTrueClient Function()? _codeClientFactory;
  GoTrueClient? _recoveryAuth;
  Object? _recoveryAttempt;
  final StreamController<bool> _authStateController =
      StreamController<bool>.broadcast();

  StreamSubscription<AuthState>? _supabaseAuthSub;
  String? _cachedUserId;
  String? _cachedSessionToken;
  String? _cachedPhoneNumber;
  String? _cachedEmail;
  String? _cachedUserName;

  SupabaseAuthRepository({
    SupabaseClient? client,
    SharedPreferences? prefs,
    GoTrueClient Function()? codeClientFactory,
  }) : _client = client ?? _getSafeSupabaseClient(),
       _codeClientFactory = codeClientFactory,
       _prefs = prefs {
    _loadFromPrefsSync();
    _init();
  }

  void _loadFromPrefsSync() {
    if (kIsWeb) return;
    if (_prefs != null) {
      final uid = _prefs.getString(_keyUserId);
      final token = _prefs.getString(_keySessionToken);
      if (isValidUuid(uid) && isValidJwt(token)) {
        _cachedUserId = uid;
        _cachedSessionToken = token;
        _cachedPhoneNumber = _prefs.getString(_keyPhoneNumber);
        _cachedEmail = _prefs.getString(_keyEmail);
        _cachedUserName = _prefs.getString(_keyUserName);
      } else if (uid != null || token != null) {
        _clearAuthDataSync();
      }
    }
  }

  void _clearAuthDataSync() {
    _cachedUserId = null;
    _cachedSessionToken = null;
    _cachedPhoneNumber = null;
    _cachedEmail = null;
    _cachedUserName = null;
    if (_prefs != null) {
      _prefs.remove(_keyUserId);
      _prefs.remove(_keySessionToken);
      _prefs.remove(_keyPhoneNumber);
      _prefs.remove(_keyEmail);
      _prefs.remove(_keyUserName);
    }
  }

  static SupabaseClient? _getSafeSupabaseClient() {
    try {
      return Supabase.instance.client;
    } catch (_) {
      // Supabase is not initialized in offline mode or unit tests
      return null;
    }
  }

  Future<void> _init() async {
    try {
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      if (kIsWeb) {
        // Supabase owns persistent sessions on web, including tab broadcasts.
        await _clearAuthData();
      } else {
        final uid = prefs.getString(_keyUserId);
        final token = prefs.getString(_keySessionToken);
        if (isValidUuid(uid) && isValidJwt(token)) {
          _cachedUserId ??= uid;
          _cachedSessionToken ??= token;
          _cachedPhoneNumber ??= prefs.getString(_keyPhoneNumber);
          _cachedEmail ??= prefs.getString(_keyEmail);
          _cachedUserName ??= prefs.getString(_keyUserName);
        } else if (uid != null || token != null) {
          await _clearAuthData();
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Failed to load cached auth from SharedPreferences: $e');
      }
    }

    final client = _client;
    if (client != null) {
      final currentSession = client.auth.currentSession;
      if (currentSession != null &&
          !currentSession.user.isAnonymous &&
          isValidUuid(currentSession.user.id) &&
          isValidJwt(currentSession.accessToken)) {
        _cachedUserId = currentSession.user.id;
        _cachedSessionToken = currentSession.accessToken;
        _cachedPhoneNumber = currentSession.user.phone;
        _cachedEmail = currentSession.user.email;
        final meta = currentSession.user.userMetadata;
        final name = meta?['full_name'] ?? meta?['name'];
        _cachedUserName = name is String && name.isNotEmpty ? name : null;
        await _persistAuthData(
          _cachedUserId,
          _cachedSessionToken,
          _cachedPhoneNumber,
          _cachedEmail,
          _cachedUserName,
        );
      }

      _supabaseAuthSub = client.auth.onAuthStateChange.listen(
        (data) async {
          if (data.event == AuthChangeEvent.passwordRecovery) {
            // Legacy recovery links are superseded by the in-app code flow.
            try {
              await client.auth.signOut();
            } on Exception {
              // Sign-out clears the local SDK session before going online.
            }
            return;
          }
          final session = data.session;
          if (session != null &&
              !session.user.isAnonymous &&
              isValidUuid(session.user.id) &&
              isValidJwt(session.accessToken)) {
            _cachedUserId = session.user.id;
            _cachedSessionToken = session.accessToken;
            _cachedPhoneNumber = session.user.phone;
            _cachedEmail = session.user.email;
            final meta = session.user.userMetadata;
            final name = meta?['full_name'] ?? meta?['name'];
            _cachedUserName = name is String && name.isNotEmpty ? name : null;
            await _persistAuthData(
              _cachedUserId,
              _cachedSessionToken,
              _cachedPhoneNumber,
              _cachedEmail,
              _cachedUserName,
            );
            if (!_authStateController.isClosed) {
              _authStateController.add(isAuthenticated);
            }
          } else if (data.event == AuthChangeEvent.signedOut) {
            _cachedUserId = null;
            _cachedSessionToken = null;
            _cachedPhoneNumber = null;
            _cachedEmail = null;
            _cachedUserName = null;
            await _clearAuthData();
            if (!_authStateController.isClosed) {
              _authStateController.add(false);
            }
          }
        },
        onError: (Object _, StackTrace _) {
          // The SDK retries network failures and emits signedOut on revocation.
        },
      );
    }

    if (!_authStateController.isClosed) {
      _authStateController.add(isAuthenticated);
    }
  }

  Future<void> _persistAuthData(
    String? userId,
    String? token,
    String? phone, [
    String? email,
    String? userName,
  ]) async {
    if (kIsWeb) return;
    try {
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      if (userId != null) await prefs.setString(_keyUserId, userId);
      if (token != null) await prefs.setString(_keySessionToken, token);
      if (phone != null) {
        await prefs.setString(_keyPhoneNumber, phone);
      } else {
        await prefs.remove(_keyPhoneNumber);
      }
      if (email != null) {
        await prefs.setString(_keyEmail, email);
      } else {
        await prefs.remove(_keyEmail);
      }
      if (userName != null) {
        await prefs.setString(_keyUserName, userName);
      } else {
        await prefs.remove(_keyUserName);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Error persisting Supabase auth: $e');
      }
    }
  }

  Future<void> _clearAuthData() async {
    try {
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      await prefs.remove(_keyUserId);
      await prefs.remove(_keySessionToken);
      await prefs.remove(_keyPhoneNumber);
      await prefs.remove(_keyEmail);
      await prefs.remove(_keyUserName);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Error clearing Supabase auth: $e');
      }
    }
  }

  @override
  bool get isAuthenticated {
    final client = _client;
    if (client != null) {
      final session = client.auth.currentSession;
      return session != null &&
          !session.user.isAnonymous &&
          isValidUuid(session.user.id) &&
          isValidJwt(session.accessToken);
    }
    // Legitimate offline access for an already authenticated user
    if (_cachedUserId != null && _cachedSessionToken != null) {
      return isValidUuid(_cachedUserId) && isValidJwt(_cachedSessionToken);
    }
    return false;
  }

  @override
  String? get currentPhoneNumber =>
      _client == null ? _cachedPhoneNumber : _client.auth.currentUser?.phone;

  @override
  String? get currentUserEmail =>
      _client == null ? _cachedEmail : _client.auth.currentUser?.email;

  @override
  String? get currentUserName {
    if (_client == null) return _cachedUserName;
    final meta = _client.auth.currentUser?.userMetadata;
    final name = meta?['full_name'] ?? meta?['name'];
    return name is String && name.isNotEmpty ? name : null;
  }

  @override
  String? get currentUserId =>
      isAuthenticated ? (_client?.auth.currentUser?.id ?? _cachedUserId) : null;

  @override
  String? get currentSessionToken => isAuthenticated
      ? (_client?.auth.currentSession?.accessToken ?? _cachedSessionToken)
      : null;

  @override
  Stream<bool> get authStateStream => _authStateController.stream;

  @override
  Future<void> sendOtp(String phoneNumber) async {
    final digitsOnly = phoneNumber.replaceAll(RegExp(r'\D'), '');
    if (digitsOnly.length < (phoneNumber.startsWith('+') ? 8 : 10) ||
        digitsOnly.length > 15) {
      throw Exception('Please enter a valid 10-digit phone number');
    }

    final formattedPhone = phoneNumber.startsWith('+')
        ? phoneNumber
        : '+91$digitsOnly';
    final client = _client;

    if (client != null && SupabaseConfig.isConfigured) {
      await client.auth.signInWithOtp(
        phone: formattedPhone,
        shouldCreateUser: false,
      );
    } else {
      throw const AuthException(
        'Cloud authentication is unavailable. Please check your network connection.',
      );
    }
    _cachedPhoneNumber = formattedPhone;
  }

  @override
  Future<bool> verifyOtp(String phoneNumber, String otp) async {
    final digitsOnly = phoneNumber.replaceAll(RegExp(r'\D'), '');
    final formattedPhone = phoneNumber.startsWith('+')
        ? phoneNumber
        : '+91$digitsOnly';
    final trimmedOtp = otp.trim();
    final client = _client;

    if (client != null && SupabaseConfig.isConfigured) {
      try {
        final response = await client.auth.verifyOTP(
          phone: formattedPhone,
          token: trimmedOtp,
          type: OtpType.sms,
        );
        final session = response.session;
        if (session != null &&
            isValidUuid(session.user.id) &&
            isValidJwt(session.accessToken)) {
          _cachedUserId = session.user.id;
          _cachedSessionToken = session.accessToken;
          _cachedPhoneNumber = session.user.phone ?? formattedPhone;
          _cachedEmail = session.user.email;
          await _persistAuthData(
            _cachedUserId,
            _cachedSessionToken,
            _cachedPhoneNumber,
            _cachedEmail,
          );
          _authStateController.add(true);
          return true;
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Phone verification failed: ${e.runtimeType}');
        }
        rethrow;
      }
    }
    return false;
  }

  GoTrueClient get _auth =>
      _client?.auth ??
      (throw const AuthException(
        'Cloud authentication is unavailable.',
        code: 'auth_unavailable',
      ));

  GoTrueClient _newCodeClient() {
    final factory = _codeClientFactory;
    if (factory != null) return factory();
    final endpoint = Uri.parse('${SupabaseConfig.url}/auth/v1');
    // GoTrue groups browser auth broadcasts by hostname. A temporary client
    // needs its own channel as well as its own in-memory session.
    final url = kIsWeb
        ? endpoint.replace(host: '${const Uuid().v4()}.invalid')
        : endpoint;
    return GoTrueClient(
      url: url.toString(),
      headers: _auth.headers,
      httpClient: kIsWeb ? _CodeAuthTransport(endpoint.host) : null,
      flowType: AuthFlowType.implicit,
      autoRefreshToken: false,
    );
  }

  @override
  Future<SignUpResult> signUpWithEmailAndPassword({
    required String email,
    required String password,
    required String name,
  }) async {
    final auth = _newCodeClient();
    try {
      try {
        final response = await auth.signUp(
          email: email.trim(),
          password: password,
          data: {'full_name': name.trim()},
        );
        if (response.session != null) {
          throw const AuthException(
            'Email confirmation is required for registration.',
            code: 'email_confirmation_required',
          );
        }
      } on AuthException catch (error) {
        if (error.code != 'user_already_exists' &&
            error.code != 'email_exists' &&
            error.message.toLowerCase() != 'user already registered') {
          rethrow;
        }
      }
      return SignUpResult(
        isSuccess: true,
        requiresEmailConfirmation: true,
        email: email.trim(),
      );
    } finally {
      await _disposeCodeClient(auth);
    }
  }

  @override
  Future<bool> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    final response = await _auth.signInWithPassword(
      email: email.trim(),
      password: password,
    );
    return response.session != null && isAuthenticated;
  }

  @override
  Future<void> sendEmailCode(String email, EmailCodePurpose purpose) async {
    final auth = _newCodeClient();
    try {
      if (purpose == EmailCodePurpose.recovery) {
        await auth.resetPasswordForEmail(email.trim());
      } else {
        await auth.resend(type: OtpType.signup, email: email.trim());
      }
    } finally {
      auth.dispose();
    }
  }

  @override
  Future<void> verifySignupCode(String email, String code) async {
    if (_auth.currentSession != null) throw AuthSessionMissingException();
    final response = await _auth.verifyOTP(
      email: email,
      token: code,
      // Use the narrow signup token type. The broader email type also accepts
      // other email token purposes.
      // ignore: deprecated_member_use
      type: OtpType.signup,
    );
    if (response.session == null) throw AuthSessionMissingException();
  }

  @override
  Future<void> verifyRecoveryCode(String email, String code) async {
    final previous = _recoveryAuth;
    _recoveryAuth = null;
    final attempt = Object();
    _recoveryAttempt = attempt;
    if (previous != null) await _disposeCodeClient(previous);
    final auth = _newCodeClient();
    try {
      final response = await auth.verifyOTP(
        email: email,
        token: code,
        type: OtpType.recovery,
      );
      if (response.session == null || !identical(_recoveryAttempt, attempt)) {
        throw AuthSessionMissingException();
      }
      _recoveryAuth = auth;
      _recoveryAttempt = null;
    } catch (_) {
      if (identical(_recoveryAttempt, attempt)) _recoveryAttempt = null;
      await _disposeCodeClient(auth);
      rethrow;
    }
  }

  @override
  Future<void> resetPassword(String password) async {
    final auth = _recoveryAuth;
    if (auth == null) throw AuthSessionMissingException();
    await auth.updateUser(UserAttributes(password: password));
    await cancelPasswordRecovery();
  }

  @override
  Future<void> cancelPasswordRecovery() async {
    _recoveryAttempt = null;
    final auth = _recoveryAuth;
    _recoveryAuth = null;
    if (auth != null) await _disposeCodeClient(auth);
  }

  Future<void> _disposeCodeClient(GoTrueClient auth) async {
    try {
      if (auth.currentSession != null) await auth.signOut();
    } on Exception {
      // The SDK clears the local session before attempting remote sign-out.
    } finally {
      auth.dispose();
    }
  }

  @override
  bool? get isCurrentEmailVerified {
    final user = _client?.auth.currentUser;
    return user == null ? null : user.emailConfirmedAt != null;
  }

  @override
  String? get pendingEmail => _client?.auth.currentUser?.newEmail;

  @override
  Future<void> requestEmailChange(String email) async {
    await _auth.updateUser(UserAttributes(email: email));
  }

  @override
  Future<void> resendEmailChange(String newEmail) async {
    final user = (await _auth.getUser()).user;
    if (user?.newEmail?.toLowerCase() != newEmail.toLowerCase()) {
      throw const AuthException(
        'Email change is no longer pending.',
        code: 'email_change_missing',
      );
    }
    final email = user?.email;
    if (email == null || email.isEmpty) {
      await requestEmailChange(newEmail);
    } else {
      await _auth.resend(type: OtpType.emailChange, email: email);
    }
  }

  @override
  Future<bool> verifyEmailChange({
    required String destination,
    required String newEmail,
    required String code,
  }) async {
    final activeId = _auth.currentUser?.id;
    final user = (await _auth.getUser()).user;
    bool matches(String? address, String input) =>
        address?.toLowerCase() == input.toLowerCase();
    if (user == null || user.id != activeId) {
      throw AuthSessionMissingException();
    }
    if (matches(user.email, newEmail) && user.emailConfirmedAt != null) {
      // A previous request can finish on the server after a network interruption.
      await _auth.refreshSession();
      return true;
    }
    if (!matches(user.newEmail, newEmail) ||
        (!matches(user.email, destination) &&
            !matches(user.newEmail, destination))) {
      throw const AuthException(
        'Email change is no longer pending.',
        code: 'email_change_missing',
      );
    }
    final auth = _newCodeClient();
    try {
      final response = await auth.verifyOTP(
        type: OtpType.emailChange,
        email: destination,
        token: code,
      );
      if (response.session == null) return false;
      if (response.user?.id != activeId || _auth.currentUser?.id != activeId) {
        throw AuthSessionMissingException();
      }
      await _auth.refreshSession();
      return true;
    } finally {
      await _disposeCodeClient(auth);
    }
  }

  @override
  Future<void> changePassword(
    String password, {
    String? currentPassword,
    String? nonce,
  }) async {
    final user = (await _auth.getUser()).user;
    if (user?.emailConfirmedAt == null) {
      throw const AuthException(
        'Verify your email first.',
        code: 'email_not_confirmed',
      );
    }
    await _auth.updateUser(
      UserAttributes(
        password: password,
        currentPassword: currentPassword,
        nonce: nonce,
      ),
    );
  }

  @override
  Future<void> reauthenticate() => _auth.reauthenticate();

  @override
  Future<bool> signInWithGoogle() async {
    final client = _client;

    if (client == null || !SupabaseConfig.isConfigured) {
      throw const AuthException(
        'Cloud authentication is unavailable. Please check your network connection.',
      );
    }

    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final serverClientId = SupabaseConfig.googleServerClientId;
        if (serverClientId.isEmpty) {
          throw const AuthException(
            'Google Sign-In needs the Google web client ID. Build with '
            '--dart-define=GOOGLE_SERVER_CLIENT_ID=<web-client-id>.',
          );
        }

        final googleSignIn = GoogleSignIn.instance;
        _googleSignInInitialization ??= googleSignIn.initialize(
          serverClientId: serverClientId,
        );
        await _googleSignInInitialization;
        final account = await googleSignIn.authenticate();
        final idToken = account.authentication.idToken;
        if (idToken == null || idToken.isEmpty) {
          throw const AuthException('Google did not return an ID token.');
        }

        await client.auth.signInWithIdToken(
          provider: OAuthProvider.google,
          idToken: idToken,
        );
        return true;
      }

      return await client.auth.signInWithOAuth(
        OAuthProvider.google,
        redirectTo: kIsWeb
            ? Uri.base.resolve('/auth/callback').toString()
            : SupabaseConfig.authCallbackUrl,
        authScreenLaunchMode: kIsWeb
            ? LaunchMode.platformDefault
            : LaunchMode.externalApplication,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Google sign-in failed: ${e.runtimeType}');
      }
      rethrow;
    }
  }

  @override
  Future<void> logout() async {
    final client = _client;
    if (client != null && SupabaseConfig.isConfigured) {
      try {
        await client.auth.signOut();
      } catch (e) {
        if (kDebugMode) {
          debugPrint(
            'Remote signOut failed (clearing local session anyway): $e',
          );
        }
      }
    }
    _cachedUserId = null;
    _cachedSessionToken = null;
    _cachedPhoneNumber = null;
    _cachedEmail = null;
    _cachedUserName = null;
    await _clearAuthData();
    _authStateController.add(false);
  }

  void dispose() {
    _supabaseAuthSub?.cancel();
    unawaited(cancelPasswordRecovery());
    _authStateController.close();
  }
}

// Forward requests to the configured Supabase endpoint from a private SDK
// broadcast channel on web. Both hostnames are constructed by this repository.
class _CodeAuthTransport extends http.BaseClient {
  _CodeAuthTransport(this.host);

  final String host;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final original = request as http.Request;
    final forwarded =
        http.Request(original.method, original.url.replace(host: host))
          ..headers.addAll(original.headers)
          ..bodyBytes = original.bodyBytes;
    return forwarded.send();
  }
}
