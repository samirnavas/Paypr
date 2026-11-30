import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../data/repositories/supabase_auth_repository.dart';
import '../../domain/repositories/i_auth_repository.dart';
import '../../core/services/widget_entry_service.dart';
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
    final saved = ref.watch(sharedPreferencesProvider)?.getStringList(_key);
    if (saved == null ||
        saved.isEmpty ||
        !SupabaseAuthRepository.isValidUuid(saved.first)) {
      return null;
    }
    final accountId = saved.elementAtOrNull(1);
    return (id: saved.first, accountId: accountId);
  }

  Future<void> start() async {
    if (state?.accountId != null) {
      throw StateError(
        'Sign in to the account you used to transfer your guest data.',
      );
    }
    if (state != null) return;
    await _save((id: const Uuid().v4(), accountId: null));
  }

  Future<void> bind(String guestId, String accountId) async {
    final guest = state;
    if (guest?.id != guestId ||
        (guest!.accountId != null && guest.accountId != accountId)) {
      throw StateError('The guest data is linked to a different account.');
    }
    if (guest.accountId == accountId) return;
    await _save((id: guest.id, accountId: accountId));
  }

  Future<void> finish(String guestId, String accountId) async {
    if (state != (id: guestId, accountId: accountId)) return;
    final prefs = ref.read(sharedPreferencesProvider);
    if (prefs == null || !await prefs.remove(_key)) {
      throw StateError('Could not save the completed transfer.');
    }
    if (ref.mounted) state = null;
  }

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
      confirmationEmail: confirmationEmail ?? this.confirmationEmail,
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
      state = state.copyWith(
        isAuthenticated: isAuth,
        isLoading: isAuth ? false : null,
        userId: repo.currentUserId,
        phoneNumber: repo.currentPhoneNumber,
        email: repo.currentUserEmail,
        userName: repo.currentUserName,
      );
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
    state = state.copyWith(
      isLoading: true,
      error: null,
      isEmailConfirmationPending: false,
    );
    try {
      final result = await _repository.signUpWithEmailAndPassword(
        email: email,
        password: password,
        name: name,
      );
      if (result.isSuccess) {
        if (result.requiresEmailConfirmation) {
          state = state.copyWith(
            isLoading: false,
            isAuthenticated: false,
            isEmailConfirmationPending: true,
            confirmationEmail: email,
            userId: result.userId,
            email: email,
            userName: name,
          );
        } else {
          state = state.copyWith(
            isLoading: false,
            isAuthenticated: true,
            isEmailConfirmationPending: false,
            userId: result.userId ?? _repository.currentUserId,
            email: email,
            userName: name,
          );
        }
        return result;
      } else {
        state = state.copyWith(
          isLoading: false,
          error: result.message ?? 'Failed to create account. Please check your info and try again.',
        );
        return result;
      }
    } on AuthException catch (e) {
      String msg = e.message;
      if (e is AuthRetryableFetchException ||
          msg.contains('SocketException') ||
          msg.contains('Failed host lookup') ||
          msg.contains('ClientException')) {
        msg = 'Network error: Unable to connect to Supabase. Please check your internet connection.';
      } else if (msg.toLowerCase().contains('already registered') ||
          msg.toLowerCase().contains('user already exists')) {
        msg = 'An account with this email already exists. Please sign in.';
      }
      state = state.copyWith(isLoading: false, error: msg);
      return SignUpResult(isSuccess: false, message: msg);
    } catch (e) {
      String msg = e.toString().replaceFirst('Exception: ', '');
      if (msg.contains('SocketException') || msg.contains('Failed host lookup')) {
        msg = 'Network error: Unable to connect to Supabase. Please check your internet connection.';
      }
      state = state.copyWith(isLoading: false, error: msg);
      return SignUpResult(isSuccess: false, message: msg);
    }
  }

  Future<bool> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    state = state.copyWith(
      isLoading: true,
      error: null,
      isEmailConfirmationPending: false,
    );
    try {
      final success = await _repository.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      if (success) {
        state = state.copyWith(
          isLoading: false,
          isAuthenticated: true,
          userId: _repository.currentUserId,
          email: email,
          userName: _repository.currentUserName,
        );
        return true;
      } else {
        state = state.copyWith(
          isLoading: false,
          error: 'Invalid credentials. Please check your email and password.',
        );
        return false;
      }
    } on AuthException catch (e) {
      String msg = e.message;
      if (e is AuthRetryableFetchException ||
          msg.contains('SocketException') ||
          msg.contains('Failed host lookup') ||
          msg.contains('ClientException')) {
        msg = 'Network error: Unable to connect to Supabase. Please check your internet connection.';
      } else if (msg.toLowerCase().contains('email not confirmed')) {
        msg = 'Please verify your email before signing in. Check your inbox for the confirmation link.';
        state = state.copyWith(
          isLoading: false,
          error: msg,
          isEmailConfirmationPending: true,
          confirmationEmail: email,
        );
        return false;
      }
      if (msg.toLowerCase().contains('invalid login credentials') ||
          msg.toLowerCase().contains('invalid_credentials')) {
        msg = 'Invalid email or password. Please try again.';
      }
      state = state.copyWith(isLoading: false, error: msg);
      return false;
    } catch (e) {
      String msg = e.toString().replaceFirst('Exception: ', '');
      if (msg.contains('SocketException') || msg.contains('Failed host lookup')) {
        msg = 'Network error: Unable to connect to Supabase. Please check your internet connection.';
      }
      state = state.copyWith(isLoading: false, error: msg);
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
        msg = 'Network error: Unable to connect to Supabase. Please check your internet connection.';
      }
      state = state.copyWith(isLoading: false, error: msg);
      return false;
    } catch (e) {
      String msg = e.toString().replaceFirst('Exception: ', '');
      if (msg.contains('SocketException') || msg.contains('Failed host lookup')) {
        msg = 'Network error: Unable to connect to Supabase. Please check your internet connection.';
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

final authControllerProvider =
    NotifierProvider<AuthController, AuthState>(AuthController.new);
