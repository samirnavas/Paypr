import 'dart:async';
import 'dart:io' show Platform, SocketException;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../core/services/browser_lock.dart';
import '../../core/services/widget_background_service.dart';
import '../../core/services/widget_entry_service.dart';
import '../../data/repositories/supabase_auth_repository.dart';
import '../../domain/repositories/i_auth_repository.dart';
import 'database_providers.dart';

final sharedPreferencesProvider = Provider<SharedPreferences?>((ref) {
  return null;
});

typedef GuestSession = ({String id, String? accountId});

final guestSessionProvider =
    NotifierProvider<GuestSessionController, GuestSession?>(
      GuestSessionController.new,
    );

class GuestSessionController extends Notifier<GuestSession?> {
  static const _key = 'paypr_guest_session';

  @override
  GuestSession? build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    if (kIsWeb && prefs != null) {
      ref.onDispose(watchBrowserPreference(_key, () async {
        try {
          await prefs.reload();
          if (ref.mounted) state = _read(prefs);
        } on Exception catch (error) {
          debugPrint('Guest preferences unavailable: ${error.runtimeType}');
        }
      }));
    }
    return _read(prefs);
  }

  GuestSession? _read(SharedPreferences? prefs) {
    final saved = prefs?.getStringList(_key);
    if (saved == null ||
        saved.isEmpty ||
        !SupabaseAuthRepository.isValidUuid(saved.first)) {
      return null;
    }
    final accountId = saved.elementAtOrNull(1);
    return (id: saved.first, accountId: accountId);
  }

  Future<void> _mutate(Future<void> Function() action) =>
      withBrowserLock('guest-session', () async {
        if (!ref.mounted) return;
        if (kIsWeb) {
          final prefs = ref.read(sharedPreferencesProvider);
          await prefs?.reload();
          if (!ref.mounted) return;
          state = _read(prefs);
        }
        await action();
      });

  Future<void> start() => _mutate(() async {
    if (state?.accountId != null) {
      throw StateError(
        'Sign in to the account you used to transfer your guest data.',
      );
    }
    if (state != null) return;
    await _save((id: const Uuid().v4(), accountId: null));
  });

  Future<void> bind(String guestId, String accountId) => _mutate(() async {
    final guest = state;
    if (guest?.id != guestId ||
        (guest!.accountId != null && guest.accountId != accountId)) {
      throw StateError('The guest data is linked to a different account.');
    }
    if (guest.accountId == accountId) return;
    await _save((id: guest.id, accountId: accountId));
  });

  Future<void> finish(String guestId, String accountId) => _mutate(() async {
    if (state != (id: guestId, accountId: accountId)) return;
    final prefs = ref.read(sharedPreferencesProvider);
    if (prefs == null || !await prefs.remove(_key)) {
      throw StateError('Could not save the completed transfer.');
    }
    if (ref.mounted) state = null;
  });

  Future<void> _save(GuestSession guest) async {
    final prefs = ref.read(sharedPreferencesProvider);
    final account = guest.accountId;
    if (prefs == null ||
        !await prefs.setStringList(_key, [guest.id, ?account])) {
      throw StateError('Could not save the guest session on this device.');
    }
    if (ref.mounted) state = guest;
  }
}

final isGuestSessionProvider = Provider<bool>((ref) {
  final guest = ref.watch(guestSessionProvider);
  return guest != null &&
      guest.accountId == null &&
      !ref.watch(authControllerProvider.select((auth) => auth.isAuthenticated));
});

final authRepositoryProvider = Provider<IAuthRepository>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  final repo = SupabaseAuthRepository(prefs: prefs);
  ref.onDispose(() {
    repo.dispose();
  });
  return repo;
});

final authStateProvider = StreamProvider<bool>((ref) {
  final repo = ref.watch(authRepositoryProvider);
  return repo.authStateStream;
});

class AuthState {
  final bool isLoading;
  final String? error;
  final String? userId;
  final String? phoneNumber;
  final String? email;
  final String? userName;
  final bool isOtpSent;
  final bool isAuthenticated;
  final bool isEmailConfirmationPending;
  final String? confirmationEmail;

  const AuthState({
    this.isLoading = false,
    this.error,
    this.userId,
    this.phoneNumber,
    this.email,
    this.userName,
    this.isOtpSent = false,
    this.isAuthenticated = false,
    this.isEmailConfirmationPending = false,
    this.confirmationEmail,
  });

  AuthState copyWith({
    bool? isLoading,
    String? error,
    String? userId,
    String? phoneNumber,
    String? email,
    String? userName,
    bool? isOtpSent,
    bool? isAuthenticated,
    bool? isEmailConfirmationPending,
    String? confirmationEmail,
  }) {
    return AuthState(
      isLoading: isLoading ?? this.isLoading,
      error: error,
      userId: userId ?? this.userId,
      phoneNumber: phoneNumber ?? this.phoneNumber,
      email: email ?? this.email,
      userName: userName ?? this.userName,
      isOtpSent: isOtpSent ?? this.isOtpSent,
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
      isEmailConfirmationPending:
          isEmailConfirmationPending ?? this.isEmailConfirmationPending,
      confirmationEmail: isEmailConfirmationPending == false
          ? null
          : confirmationEmail ?? this.confirmationEmail,
    );
  }
}

class AuthController extends Notifier<AuthState> {
  IAuthRepository get _repository => ref.read(authRepositoryProvider);
  StreamSubscription<bool>? _authSub;

  @override
  AuthState build() {
    final repo = ref.watch(authRepositoryProvider);

    _authSub?.cancel();
    _authSub = repo.authStateStream.listen((isAuth) {
      if (isAuth && repo.isAuthenticated) {
        _acceptSession();
      } else if (state.isAuthenticated) {
        state = const AuthState();
      }
    });

    ref.onDispose(() {
      _authSub?.cancel();
    });

    return AuthState(
      isAuthenticated: repo.isAuthenticated,
      userId: repo.currentUserId,
      phoneNumber: repo.currentPhoneNumber,
      email: repo.currentUserEmail,
      userName: repo.currentUserName,
    );
  }

  void clearConfirmationPending() {
    state = state.copyWith(
      isEmailConfirmationPending: false,
      confirmationEmail: null,
      error: null,
    );
  }

  Future<bool> sendOtp(String phone) async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      await _repository.sendOtp(phone);
      state = state.copyWith(
        isLoading: false,
        phoneNumber: phone,
        isOtpSent: true,
      );
      return true;
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
      return false;
    }
  }

  Future<bool> verifyOtp(String otp) async {
    if (state.phoneNumber == null) return false;
    state = state.copyWith(isLoading: true, error: null);
    try {
      final success = await _repository.verifyOtp(state.phoneNumber!, otp);
      if (success) {
        state = state.copyWith(
          isLoading: false,
          isAuthenticated: true,
          userId: _repository.currentUserId,
          phoneNumber: _repository.currentPhoneNumber ?? state.phoneNumber,
        );
        return true;
      } else {
        state = state.copyWith(
          isLoading: false,
          error: 'Invalid verification code. Please try again.',
        );
        return false;
      }
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
      return false;
    }
  }

  Future<SignUpResult> signUpWithEmailAndPassword({
    required String email,
    required String password,
    required String name,
  }) async {
    state = state.copyWith(isLoading: true, isEmailConfirmationPending: false);
    try {
      final result = await _repository.signUpWithEmailAndPassword(
        email: email,
        password: password,
        name: name,
      );
      if (result.isSuccess && result.requiresEmailConfirmation) {
        state = AuthState(
          isEmailConfirmationPending: true,
          confirmationEmail: email,
        );
      } else if (result.isSuccess && _repository.isAuthenticated) {
        _acceptSession();
      } else {
        state = state.copyWith(
          isLoading: false,
          error: result.message ?? 'Could not create your account. Try again.',
        );
      }
      return result;
    } catch (error) {
      final message = emailAuthError(error);
      state = state.copyWith(isLoading: false, error: message);
      return SignUpResult(isSuccess: false, message: message);
    }
  }

  Future<void> verifySignupCode(String email, String code) async {
    await _repository.verifySignupCode(email, code);
    _acceptSession();
  }

  void _acceptSession() {
    final repository = _repository;
    state = AuthState(
      isAuthenticated: repository.isAuthenticated,
      userId: repository.currentUserId,
      phoneNumber: repository.currentPhoneNumber,
      email: repository.currentUserEmail,
      userName: repository.currentUserName,
    );
  }

  Future<bool> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    state = state.copyWith(isLoading: true, isEmailConfirmationPending: false);
    try {
      final success = await _repository.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      if (success) {
        _acceptSession();
      } else {
        state = state.copyWith(
          isLoading: false,
          error: 'Invalid email or password.',
        );
      }
      return success;
    } on AuthException catch (error) {
      if (error.code == 'email_not_confirmed' ||
          error.message.toLowerCase() == 'email not confirmed') {
        state = AuthState(
          isEmailConfirmationPending: true,
          confirmationEmail: email,
        );
      } else {
        state = state.copyWith(isLoading: false, error: emailAuthError(error));
      }
      return false;
    } catch (error) {
      state = state.copyWith(isLoading: false, error: emailAuthError(error));
      return false;
    }
  }

  Future<bool> signInWithGoogle() async {
    state = state.copyWith(
      isLoading: true,
      error: null,
      isEmailConfirmationPending: false,
    );
    try {
      final repository = _repository;
      final started = await repository.signInWithGoogle();
      if (!started) {
        state = state.copyWith(
          isLoading: false,
          error: 'Google Sign-In was cancelled or could not be launched.',
        );
      } else if (repository.isAuthenticated) {
        state = state.copyWith(
          isLoading: false,
          isAuthenticated: true,
          userId: repository.currentUserId,
          phoneNumber: repository.currentPhoneNumber,
          email: repository.currentUserEmail,
          userName: repository.currentUserName,
        );
      }
      return started;
    } on AuthException catch (e) {
      String msg = e.message;
      if (e is AuthRetryableFetchException ||
          msg.contains('SocketException') ||
          msg.contains('Failed host lookup') ||
          msg.contains('ClientException')) {
        msg =
            'Network error: Unable to connect to Supabase. Please check your internet connection.';
      }
      state = state.copyWith(isLoading: false, error: msg);
      return false;
    } catch (e) {
      String msg = e.toString().replaceFirst('Exception: ', '');
      if (msg.contains('SocketException') ||
          msg.contains('Failed host lookup')) {
        msg =
            'Network error: Unable to connect to Supabase. Please check your internet connection.';
      }
      state = state.copyWith(isLoading: false, error: msg);
      return false;
    }
  }

  void resetLoading() {
    if (state.isLoading) {
      state = state.copyWith(isLoading: false);
    }
  }

  Future<void> logout() async {
    state = state.copyWith(isLoading: true);
    await WidgetBackgroundService.clear();
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await WidgetEntryService.clear();
      } catch (error) {
        debugPrint('Could not clear widget entry context: $error');
      }
    }
    try {
      ref.read(syncEngineProvider).dispose();
      await ref.read(appDatabaseProvider).close();
    } catch (_) {}
    await _repository.logout();
    state = const AuthState(isAuthenticated: false);
  }
}

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

String emailAuthError(Object error, {bool verifying = false}) {
  if (error is AuthRetryableFetchException &&
      (int.tryParse(error.statusCode ?? '') ?? 0) >= 500) {
    if (error.message.toLowerCase().contains(
      'error sending confirmation email',
    )) {
      return 'Could not send the verification email. Try again later.';
    }
    return 'The authentication service is temporarily unavailable. Try again later.';
  }
  if (error is AuthRetryableFetchException ||
      error is TimeoutException ||
      error is SocketException ||
      error is http.ClientException) {
    return 'Check your internet connection and try again.';
  }
  if (error is AuthException) {
    if (error.statusCode == '429' ||
        (error.code?.startsWith('over_') ?? false)) {
      return 'Too many requests. Wait a minute and try again.';
    }
    return switch (error.code) {
      'invalid_credentials' => 'Invalid email or password.',
      'otp_expired' || 'otp_disabled' || 'bad_otp' =>
        'This code is invalid, expired, or already used. Request a new code.',
      'weak_password' => 'Choose a stronger password and try again.',
      'same_password' =>
        'Choose a password different from your current password.',
      'email_address_invalid' || 'validation_failed' when !verifying =>
        'Check your email address and try again.',
      'email_confirmation_required' ||
      'auth_unavailable' ||
      'email_provider_disabled' =>
        'Email authentication is temporarily unavailable.',
      'email_change_missing' =>
        'Start the email change again to get new codes.',
      'email_exists' || 'user_already_exists' =>
        'This address could not be added. Try a different address.',
      'email_not_confirmed' => 'Verify your email address first.',
      'session_not_found' || 'session_expired' =>
        'Your session has expired. Sign in or request a new recovery code.',
      'invalid_current_password' => 'The current password is incorrect.',
      'reauthentication_not_valid' =>
        'The security code is invalid or expired.',
      _ when error is AuthSessionMissingException =>
        'Your session has expired. Sign in or request a new recovery code.',
      _ when verifying && error.statusCode == '403' =>
        'This code is invalid, expired, or already used. Request a new code.',
      _ => 'Could not complete the request. Try again.',
    };
  }
  return 'Could not complete the request. Try again.';
}
