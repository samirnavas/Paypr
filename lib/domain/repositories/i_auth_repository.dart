enum EmailCodePurpose { signup, recovery }

class SignUpResult {
  final bool isSuccess;
  final bool requiresEmailConfirmation;
  final String? userId;
  final String? email;
  final String? message;

  const SignUpResult({
    required this.isSuccess,
    this.requiresEmailConfirmation = false,
    this.userId,
    this.email,
    this.message,
  });
}

abstract class IAuthRepository {
  Future<void> sendOtp(String phoneNumber);
  Future<bool> verifyOtp(String phoneNumber, String otp);
  Future<SignUpResult> signUpWithEmailAndPassword({
    required String email,
    required String password,
    required String name,
  });
  Future<bool> signInWithEmailAndPassword({
    required String email,
    required String password,
  });
  Future<void> sendEmailCode(String email, EmailCodePurpose purpose);
  Future<void> verifySignupCode(String email, String code);
  Future<void> verifyRecoveryCode(String email, String code);
  Future<void> resetPassword(String password);
  Future<void> cancelPasswordRecovery();
  Future<void> requestEmailChange(String email);
  Future<bool> verifyEmailChange({
    required String destination,
    required String newEmail,
    required String code,
  });
  Future<void> resendEmailChange(String newEmail);
  Future<void> changePassword(
    String password, {
    String? currentPassword,
    String? nonce,
  });
  Future<void> reauthenticate();
  Future<bool> signInWithGoogle();
  Future<void> logout();
  Stream<bool> get authStateStream;
  bool get isAuthenticated;
  String? get currentPhoneNumber;
  String? get currentUserId;
  String? get currentSessionToken;
  String? get currentUserEmail;
  bool? get isCurrentEmailVerified;
  String? get pendingEmail;
  String? get currentUserName;
}
