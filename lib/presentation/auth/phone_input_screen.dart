import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/app_links.dart';
import '../../core/constants/strings.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../domain/repositories/i_auth_repository.dart';
import '../providers/auth_providers.dart';
import '../providers/profile_session_controller.dart';
import 'app_root_gate.dart';
import '../../core/widgets/paypr_logo.dart';

import 'email_auth_flow.dart';
import 'otp_screen.dart';
import 'setup_mode_switcher.dart';

enum AuthMode { signUp, login }

class PhoneInputScreen extends ConsumerStatefulWidget {
  const PhoneInputScreen({
    super.key,
    this.initialMode = AuthMode.signUp,
    this.convertingGuest = false,
  });

  final AuthMode initialMode;
  final bool convertingGuest;

  @override
  ConsumerState<PhoneInputScreen> createState() => _PhoneInputScreenState();
}

class _PhoneInputScreenState extends ConsumerState<PhoneInputScreen>
    with WidgetsBindingObserver {
  late AuthMode _authMode = widget.initialMode;
  bool _obscurePassword = true;
  bool _isBootstrapping = false;
  bool _googleInProgress = false;
  bool _didOpenRoot = false;

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();

  String? _errorMessage;
  String? _notice;
  bool _savingCredentials = false;

  bool get _hasMinimumPasswordLength =>
      _passwordController.text.length >= minimumPasswordLength;

  void _openRoot({String? loginUserId}) {
    if (!mounted || _didOpenRoot) return;
    _didOpenRoot = true;
    if (loginUserId != null) {
      unawaited(
        ref
            .read(profileSessionProvider.notifier)
            .loadProfilesForUser(loginUserId, isLogin: true),
      );
    }
    Navigator.of(context).pushAndRemoveUntil(
      createAdaptivePageRoute<void>(builder: (_) => const AppRootGate()),
      (_) => false,
    );
  }

  Future<void> _continueAsGuest() async {
    if (_isBootstrapping) return;
    setState(() => _isBootstrapping = true);
    try {
      await ref.read(guestSessionProvider.notifier).start();
      if (!mounted) return;
      final navigator = Navigator.of(context);
      if (navigator.canPop()) {
        navigator.pop();
      } else {
        await WidgetsBinding.instance.endOfFrame;
        _openRoot();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _errorMessage = ref.read(guestSessionProvider)?.accountId != null
            ? 'Sign in to the account you used to transfer your guest data.'
            : 'Could not start a guest session. Please try again.';
        _isBootstrapping = false;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _googleInProgress) {
      Future.delayed(const Duration(milliseconds: 1500), () {
        if (mounted &&
            _googleInProgress &&
            !ref.read(authControllerProvider).isAuthenticated) {
          setState(() {
            _isBootstrapping = false;
            _googleInProgress = false;
          });
        }
      });
    }
  }

  void _handleGoogleSignIn() async {
    if (_isBootstrapping) return;
    setState(() {
      _errorMessage = null;
      _isBootstrapping = true;
      _googleInProgress = true;
    });

    try {
      final launched = await ref
          .read(authControllerProvider.notifier)
          .signInWithGoogle();
      if (!launched && mounted) {
        setState(() {
          _errorMessage =
              ref.read(authControllerProvider).error ??
              'Google sign in was cancelled or failed.';
          _isBootstrapping = false;
          _googleInProgress = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _errorMessage =
              'Could not sign in with Google. Check your connection and try again.';
          _isBootstrapping = false;
          _googleInProgress = false;
        });
      }
    }
  }

  Future<void> _openVerification(String email, {required bool codeSent}) async {
    final repository = ref.read(authRepositoryProvider);
    final controller = ref.read(authControllerProvider.notifier);
    await Navigator.of(context).push<bool>(
      createAdaptivePageRoute(
        builder: (_) => OtpScreen(
          title: 'Verify Your Email',
          destination: email,
          codeSent: codeSent,
          description: codeSent
              ? 'If this address can be registered, a six-digit code was sent to'
              : null,
          editLabel: codeSent ? 'Change email address' : 'Back to sign in',
          verify: (_, code) async {
            await controller.verifySignupCode(email, code);
            return true;
          },
          resend: () =>
              repository.sendEmailCode(email, EmailCodePurpose.signup),
        ),
      ),
    );
    if (mounted && !_didOpenRoot) {
      controller.clearConfirmationPending();
      _passwordController.clear();
      _confirmPasswordController.clear();
    }
  }

  Future<void> _openAddressFlow(AuthAddressPurpose purpose) async {
    final complete = await Navigator.of(context).push<bool>(
      createAdaptivePageRoute(
        builder: (_) => AuthAddressScreen(
          purpose: purpose,
          initialAddress: purpose == AuthAddressPurpose.recovery
              ? _emailController.text.trim()
              : '',
        ),
      ),
    );
    if (!mounted ||
        complete != true ||
        purpose != AuthAddressPurpose.recovery) {
      return;
    }
    _passwordController.clear();
    setState(() {
      _authMode = AuthMode.login;
      _errorMessage = null;
      _notice = 'Password updated. Sign in with your new password.';
    });
  }

  Future<void> _handleSubmit() async {
    if (_isBootstrapping) return;
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    final name = _nameController.text.trim();
    final isSignUp = _authMode == AuthMode.signUp;

    String? error;
    if (!isValidAuthEmail(email)) {
      error = 'Please enter a valid email address';
    } else if (isSignUp && name.isEmpty) {
      error = 'Please enter your full name';
    } else if (isSignUp && !_hasMinimumPasswordLength) {
      error = 'Password must be at least $minimumPasswordLength characters';
    } else if (isSignUp && !hasPasswordUppercase(password)) {
      error = 'Password must include an uppercase letter';
    } else if (isSignUp && _confirmPasswordController.text != password) {
      error = 'Passwords do not match';
    } else if (password.isEmpty) {
      error = 'Please enter your password';
    }
    if (error != null) {
      setState(() => _errorMessage = error);
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _errorMessage = null;
      _notice = null;
      _isBootstrapping = true;
      _savingCredentials = true;
    });
    final controller = ref.read(authControllerProvider.notifier);
    try {
      if (isSignUp) {
        final result = await controller.signUpWithEmailAndPassword(
          email: email,
          password: password,
          name: name,
        );
        if (!mounted) return;
        if (result.isSuccess && result.requiresEmailConfirmation) {
          await _openVerification(email, codeSent: true);
        } else if (!result.isSuccess) {
          setState(
            () => _errorMessage = result.message ?? 'Failed to create account',
          );
        }
      } else {
        final success = await controller.signInWithEmailAndPassword(
          email: email,
          password: password,
        );
        if (!success && mounted) {
          final auth = ref.read(authControllerProvider);
          if (auth.isEmailConfirmationPending) {
            await _openVerification(email, codeSent: false);
          } else {
            setState(() => _errorMessage = auth.error ?? 'Sign in failed');
          }
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _isBootstrapping = false;
          _savingCredentials = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authControllerProvider, (previous, next) {
      final justAuthenticated =
          (previous?.isAuthenticated != true && next.isAuthenticated) ||
          (previous?.isEmailConfirmationPending == true &&
              next.isAuthenticated);

      if (justAuthenticated && mounted) {
        if (_savingCredentials) TextInput.finishAutofillContext();
        _openRoot(loginUserId: next.userId);
      }
    });
    final authState = ref.watch(authControllerProvider);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final busy = authState.isLoading || _isBootstrapping;

    return AdaptiveScaffold(
      backgroundColor: colors.surface,
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              spacing: 12,
                              children: [
                                const PayprLogo(size: 54),
                                Flexible(
                                  child: Text(
                                    AppStrings.appName,
                                    style: theme.textTheme.headlineLarge,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              widget.convertingGuest
                                  ? 'Back up your workspaces and keep your data in sync across devices.'
                                  : 'Secure Cloud Accounting & Sync',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 24),
                            _AuthModeGroup(
                              mode: _authMode,
                              onChanged: busy
                                  ? null
                                  : (mode) {
                                      HapticFeedback.lightImpact();
                                      setState(() {
                                        _authMode = mode;
                                        _errorMessage = null;
                                        _notice = null;
                                        _passwordController.clear();
                                        _confirmPasswordController.clear();
                                      });
                                    },
                            ),
                            const SizedBox(height: 24),
                            AutofillGroup(
                              onDisposeAction: AutofillContextAction.cancel,
                              child: _buildForm(context, busy: busy),
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 20),
                          child: Column(
                            children: [
                              if (!widget.convertingGuest &&
                                  _authMode == AuthMode.signUp)
                                TextButton(
                                  onPressed: busy ? null : _continueAsGuest,
                                  child: const Text(
                                    'Continue as guest for offline access',
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              const SizedBox(height: 8),
                              _LegalNoticeText(
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                                linkColor: colors.primary,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPasswordRequirement(
    BuildContext context,
    String label, {
    required bool isMet,
  }) {
    final theme = Theme.of(context);
    final color = isMet
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurfaceVariant;
    return Semantics(
      container: true,
      label: label,
      checked: isMet,
      excludeSemantics: true,
      child: Row(
        spacing: 8,
        children: [
          Icon(
            isMet
                ? Icons.check_circle_outline_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 16,
            color: color,
          ),
          Flexible(
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildForm(BuildContext context, {required bool busy}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isSignUp = _authMode == AuthMode.signUp;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: colors.outlineVariant),
    );
    return Theme(
      data: theme.copyWith(
        inputDecorationTheme: theme.inputDecorationTheme.copyWith(
          filled: true,
          fillColor: colors.secondaryContainer.withValues(alpha: 0.45),
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(
            borderSide: BorderSide(color: colors.primary, width: 2),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isSignUp) ...[
            AuthTextField(
              key: const Key('signup_name_field'),
              label: 'Full Name',
              controller: _nameController,
              enabled: !busy,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.name],
              icon: Icons.person_outline_rounded,
            ),
            const SizedBox(height: 12),
          ],
          AuthTextField(
            key: const Key('auth_email_field'),
            label: 'Email Address',
            controller: _emailController,
            enabled: !busy,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.username, AutofillHints.email],
            icon: Icons.email_outlined,
          ),
          const SizedBox(height: 12),
          AuthTextField(
            key: const Key('auth_password_field'),
            label: 'Password',
            controller: _passwordController,
            enabled: !busy,
            obscureText: _obscurePassword,
            toggleVisibility: () =>
                setState(() => _obscurePassword = !_obscurePassword),
            textInputAction: isSignUp
                ? TextInputAction.next
                : TextInputAction.done,
            autofillHints: [
              isSignUp ? AutofillHints.newPassword : AutofillHints.password,
            ],
            icon: Icons.lock_outline_rounded,
            onChanged: isSignUp
                ? (_) => setState(() => _errorMessage = null)
                : null,
            onSubmitted: isSignUp ? null : _handleSubmit,
          ),
          if (isSignUp) ...[
            const SizedBox(height: 8),
            _buildPasswordRequirement(
              context,
              'At least $minimumPasswordLength characters',
              isMet: _hasMinimumPasswordLength,
            ),
            const SizedBox(height: 4),
            _buildPasswordRequirement(
              context,
              'At least one uppercase letter',
              isMet: hasPasswordUppercase(_passwordController.text),
            ),
            const SizedBox(height: 12),
            AuthTextField(
              key: const Key('signup_confirm_password_field'),
              label: 'Confirm Password',
              controller: _confirmPasswordController,
              enabled: !busy,
              obscureText: _obscurePassword,
              autofillHints: const [AutofillHints.newPassword],
              icon: Icons.lock_outline_rounded,
              onSubmitted: _handleSubmit,
            ),
          ],
          if (!isSignUp)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: AdaptiveButton(
                type: AdaptiveButtonType.text,
                onPressed: busy
                    ? null
                    : () => _openAddressFlow(AuthAddressPurpose.recovery),
                child: const Text('Forgot password?'),
              ),
            ),
          if (_notice != null)
            Semantics(liveRegion: true, child: Text(_notice!)),
          if (_errorMessage != null) ...[
            const SizedBox(height: 12),
            AuthFormError(_errorMessage!),
          ],
          const SizedBox(height: 20),
          AdaptiveButton(
            onPressed: busy ? null : _handleSubmit,
            isFullWidth: true,
            height: 52,
            isLoading: busy,
            child: Text(
              _authMode == AuthMode.login ? 'Sign In' : 'Create Account',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),

          const SizedBox(height: 16),
          Row(
            spacing: 12,
            children: [
              const Expanded(child: Divider()),
              Text(
                'or',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const Expanded(child: Divider()),
            ],
          ),
          const SizedBox(height: 16),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              side: BorderSide(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: busy ? null : _handleGoogleSignIn,
            child: busy && _isBootstrapping && _emailController.text.isEmpty
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const _GoogleGLogo(size: 18),
                      const SizedBox(width: 12),
                      const Flexible(
                        child: Text(
                          'Continue with Google',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
          if (!isSignUp)
            AdaptiveButton(
              type: AdaptiveButtonType.text,
              onPressed: busy
                  ? null
                  : () => _openAddressFlow(AuthAddressPurpose.phoneSignIn),
              child: const Text('Sign in with phone'),
            ),
        ],
      ),
    );
  }
}

class _AuthModeGroup extends StatelessWidget {
  const _AuthModeGroup({required this.mode, required this.onChanged});

  final AuthMode mode;
  final ValueChanged<AuthMode>? onChanged;

  @override
  Widget build(BuildContext context) {
    if (AdaptiveThemeHelper.isIos(context)) {
      return CupertinoSlidingSegmentedControl<AuthMode>(
        groupValue: mode,
        onValueChanged: (value) {
          if (value != null && value != mode) onChanged?.call(value);
        },
        disabledChildren: onChanged == null
            ? AuthMode.values.toSet()
            : const {},
        children: const {
          AuthMode.signUp: Text('Sign Up'),
          AuthMode.login: Text('Sign In'),
        },
      );
    }
    return SetupModeSwitcher(
      selected: mode,
      onChanged: onChanged,
      options: {
        for (final option in AuthMode.values)
          option: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 6,
            children: [
              if (mode == option)
                Icon(
                  option == AuthMode.signUp
                      ? Icons.person_add_rounded
                      : Icons.login_rounded,
                  size: 18,
                ),
              Flexible(
                child: Text(
                  option == AuthMode.signUp ? 'Sign Up' : 'Sign In',
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
      },
    );
  }
}

class _GoogleGLogo extends StatelessWidget {
  final double size;
  const _GoogleGLogo({this.size = 20});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: Size(size, size), painter: _GoogleGLogoPainter());
  }
}

class _GoogleGLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 48.0;
    canvas.save();
    canvas.scale(scale, scale);

    final bluePaint = Paint()
      ..color = const Color(0xFF4285F4)
      ..style = PaintingStyle.fill;
    final greenPaint = Paint()
      ..color = const Color(0xFF34A853)
      ..style = PaintingStyle.fill;
    final yellowPaint = Paint()
      ..color = const Color(0xFFFBBC05)
      ..style = PaintingStyle.fill;
    final redPaint = Paint()
      ..color = const Color(0xFFEA4335)
      ..style = PaintingStyle.fill;

    // Blue: horizontal bar and upper right section
    final bluePath = Path()
      ..moveTo(46.98, 24.55)
      ..cubicTo(46.98, 22.92, 46.83, 21.36, 46.56, 19.86)
      ..lineTo(24, 19.86)
      ..lineTo(24, 28.98)
      ..lineTo(36.92, 28.98)
      ..cubicTo(36.36, 31.98, 34.66, 34.52, 32.11, 36.22)
      ..lineTo(32.11, 42.18)
      ..lineTo(39.87, 42.18)
      ..cubicTo(44.41, 38.01, 46.98, 31.86, 46.98, 24.55)
      ..close();
    canvas.drawPath(bluePath, bluePaint);

    // Green: bottom curve
    final greenPath = Path()
      ..moveTo(24, 48)
      ..cubicTo(30.48, 48, 35.91, 45.85, 39.87, 42.18)
      ..lineTo(32.11, 36.22)
      ..cubicTo(29.96, 37.66, 27.22, 38.52, 24, 38.52)
      ..cubicTo(17.75, 38.52, 12.46, 34.29, 10.57, 28.58)
      ..lineTo(2.57, 28.58)
      ..lineTo(2.57, 34.78)
      ..cubicTo(6.52, 42.62, 14.62, 48, 24, 48)
      ..close();
    canvas.drawPath(greenPath, greenPaint);

    // Yellow: left curve
    final yellowPath = Path()
      ..moveTo(10.57, 28.58)
      ..cubicTo(10.09, 27.14, 9.82, 25.6, 9.82, 24)
      ..cubicTo(9.82, 22.4, 10.09, 20.86, 10.57, 19.42)
      ..lineTo(10.57, 13.22)
      ..lineTo(2.57, 13.22)
      ..cubicTo(0.93, 16.48, 0, 20.13, 0, 24)
      ..cubicTo(0, 27.87, 0.93, 31.52, 2.57, 34.78)
      ..lineTo(10.57, 28.58)
      ..close();
    canvas.drawPath(yellowPath, yellowPaint);

    // Red: top curve
    final redPath = Path()
      ..moveTo(24, 9.48)
      ..cubicTo(27.52, 9.48, 30.68, 10.69, 33.17, 13.06)
      ..lineTo(40.06, 6.17)
      ..cubicTo(35.9, 2.34, 30.48, 0, 24, 0)
      ..cubicTo(14.62, 0, 6.52, 5.38, 2.57, 13.22)
      ..lineTo(10.57, 19.42)
      ..cubicTo(12.46, 13.71, 17.75, 9.48, 24, 9.48)
      ..close();
    canvas.drawPath(redPath, redPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _LegalNoticeText extends StatefulWidget {
  const _LegalNoticeText({required this.style, required this.linkColor});

  final TextStyle? style;
  final Color linkColor;

  @override
  State<_LegalNoticeText> createState() => _LegalNoticeTextState();
}

class _LegalNoticeTextState extends State<_LegalNoticeText> {
  TapGestureRecognizer? _termsRecognizer;
  TapGestureRecognizer? _privacyRecognizer;

  @override
  void initState() {
    super.initState();
    final terms = AppLinks.termsOfServiceUri;
    if (terms != null) {
      _termsRecognizer = TapGestureRecognizer()
        ..onTap = () => launchUrl(terms, mode: LaunchMode.externalApplication);
    }
    final privacy = AppLinks.privacyPolicyUri;
    if (privacy != null) {
      _privacyRecognizer = TapGestureRecognizer()
        ..onTap = () =>
            launchUrl(privacy, mode: LaunchMode.externalApplication);
    }
  }

  @override
  void dispose() {
    _termsRecognizer?.dispose();
    _privacyRecognizer?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final linkStyle = widget.style?.copyWith(
      color: widget.linkColor,
      decoration: TextDecoration.underline,
    );
    return Text.rich(
      TextSpan(
        style: widget.style,
        children: [
          const TextSpan(text: 'By continuing, you agree to the '),
          TextSpan(
            text: 'Terms of Service',
            style: _termsRecognizer == null ? null : linkStyle,
            recognizer: _termsRecognizer,
          ),
          const TextSpan(text: ' & '),
          TextSpan(
            text: 'Privacy Policy',
            style: _privacyRecognizer == null ? null : linkStyle,
            recognizer: _privacyRecognizer,
          ),
        ],
      ),
      textAlign: TextAlign.center,
    );
  }
}
