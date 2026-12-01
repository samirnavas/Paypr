import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/app_links.dart';
import '../../core/constants/strings.dart';
import '../../core/constants/typography.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/liquid_glass_card.dart';
import '../providers/auth_providers.dart';
import '../providers/profile_session_controller.dart';
import 'app_root_gate.dart';
import '../../core/widgets/paypr_logo.dart';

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
  bool _didOpenRoot = false;

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  String? _errorMessage;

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
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _isBootstrapping) {
      Future.delayed(const Duration(milliseconds: 1500), () {
        if (mounted &&
            _isBootstrapping &&
            !ref.read(authControllerProvider).isAuthenticated) {
          setState(() => _isBootstrapping = false);
        }
      });
    }
  }

  void _handleGoogleSignIn() async {
    if (_isBootstrapping) return;
    setState(() {
      _errorMessage = null;
      _isBootstrapping = true;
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
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _errorMessage =
              'Could not sign in with Google. Check your connection and try again.';
          _isBootstrapping = false;
        });
      }
    }
  }

  void _handleSubmit() async {
    if (_isBootstrapping) return;
    final email = _emailController.text.trim();
    final password = _passwordController.text.trim();
    final name = _nameController.text.trim();

    if (email.isEmpty || !email.contains('@')) {
      setState(() => _errorMessage = 'Please enter a valid email address');
      return;
    }
    if (password.length < 6) {
      setState(() => _errorMessage = 'Password must be at least 6 characters');
      return;
    }

    setState(() {
      _errorMessage = null;
      _isBootstrapping = true;
    });

    try {
      if (_authMode == AuthMode.signUp) {
        if (name.isEmpty) {
          setState(() {
            _errorMessage = 'Please enter your full name';
            _isBootstrapping = false;
          });
          return;
        }

        final result = await ref
            .read(authControllerProvider.notifier)
            .signUpWithEmailAndPassword(
              email: email,
              password: password,
              name: name,
            );

        if (result.isSuccess) {
          if (result.requiresEmailConfirmation) {
            // Handled reactively by AuthState.isEmailConfirmationPending
            return;
          }

          final userId =
              ref.read(authControllerProvider).userId ??
              ref.read(authRepositoryProvider).currentUserId;

          if (userId != null) _openRoot();
        } else if (mounted) {
          final err = ref.read(authControllerProvider).error ?? result.message;
          setState(() => _errorMessage = err ?? 'Failed to create account');
        }
      } else {
        final success = await ref
            .read(authControllerProvider.notifier)
            .signInWithEmailAndPassword(email: email, password: password);

        if (success && mounted) {
          final userId =
              ref.read(authControllerProvider).userId ??
              ref.read(authRepositoryProvider).currentUserId;

          if (userId != null) _openRoot(loginUserId: userId);
        } else if (!success && mounted) {
          final err = ref.read(authControllerProvider).error;
          setState(() => _errorMessage = err ?? 'Sign in failed');
        }
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorMessage =
              'Could not request a code. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBootstrapping = false);
      }
    }
  }

  Widget _buildEmailConfirmationPendingView(
    BuildContext context,
    AuthState authState,
    bool isIos,
    bool isDark,
  ) {
    final email = authState.confirmationEmail ?? _emailController.text.trim();
    final primaryColor = isIos
        ? CupertinoTheme.of(context).primaryColor
        : Theme.of(context).colorScheme.primary;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const SizedBox(height: 16),
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: primaryColor.withValues(alpha: 0.12),
            shape: BoxShape.circle,
          ),
          child: Icon(
            isIos ? CupertinoIcons.mail_solid : Icons.mark_email_read_rounded,
            color: primaryColor,
            size: 38,
          ),
        ),
        const SizedBox(height: 20),
        const Text(
          'Verify Your Email',
          style: AppTypography.displayMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          'We have sent a verification link to:',
          style: AppTypography.bodyMedium.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white10
                : Colors.black.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text(
            email,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: isIos
                  ? (isDark ? Colors.white : Colors.black)
                  : Theme.of(context).colorScheme.onSurface,
            ),
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Please open your email and tap the confirmation link to activate your account. Once verified, return here to sign in.',
          style: AppTypography.bodySmall.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 13,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 28),
        AdaptiveButton(
          onPressed: () {
            ref
                .read(authControllerProvider.notifier)
                .clearConfirmationPending();
            setState(() {
              _authMode = AuthMode.login;
              _errorMessage = null;
            });
          },
          isFullWidth: true,
          height: 52,
          child: const Text(
            'Proceed to Sign In',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: () {
            ref
                .read(authControllerProvider.notifier)
                .clearConfirmationPending();
            setState(() {
              _authMode = AuthMode.signUp;
              _errorMessage = null;
            });
          },
          child: Text(
            'Use a different email address',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: primaryColor,
            ),
          ),
        ),
      ],
    );

    return isIos
        ? LiquidGlassCard(
            borderRadius: 24,
            padding: const EdgeInsets.all(20),
            child: content,
          )
        : Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(
                color: Theme.of(
                  context,
                ).colorScheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            child: Padding(padding: const EdgeInsets.all(20.0), child: content),
          );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authControllerProvider, (previous, next) {
      final justAuthenticated =
          (previous?.isAuthenticated != true && next.isAuthenticated) ||
          (previous?.isEmailConfirmationPending == true &&
              next.isAuthenticated);

      if (justAuthenticated && mounted) {
        _openRoot(loginUserId: next.userId);
      }
    });
    final authState = ref.watch(authControllerProvider);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final busy = authState.isLoading || _isBootstrapping;
    final pending = authState.isEmailConfirmationPending;

    return Scaffold(
      backgroundColor: colors.surface,
      appBar: AppBar(
        backgroundColor: colors.surface,
        scrolledUnderElevation: 0,
      ),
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
                            if (pending)
                              _buildEmailConfirmationPendingView(
                                context,
                                authState,
                                isIos,
                                isDark,
                              )
                            else ...[
                              _AuthModeGroup(
                                mode: _authMode,
                                onChanged: busy
                                    ? null
                                    : (mode) {
                                        HapticFeedback.lightImpact();
                                        setState(() {
                                          _authMode = mode;
                                          _errorMessage = null;
                                        });
                                      },
                              ),
                              const SizedBox(height: 24),
                              _buildForm(context, busy: busy),
                            ],
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 20),
                          child: Column(
                            children: [
                              if (!widget.convertingGuest &&
                                  !pending &&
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

  Widget _buildForm(BuildContext context, {required bool busy}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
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
          if (_authMode == AuthMode.signUp) ...[
            TextField(
              key: const Key('signup_name_field'),
              controller: _nameController,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Full Name',
                hintText: 'e.g. John Doe',
                prefixIcon: Icon(Icons.person_outline_rounded),
              ),
            ),
            const SizedBox(height: 12),
          ],

          TextField(
            key: const Key('auth_email_field'),
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: 'Email Address',
              hintText: 'name@example.com',
              prefixIcon: Icon(Icons.email_outlined),
            ),
          ),
          const SizedBox(height: 12),

          TextField(
            key: const Key('auth_password_field'),
            controller: _passwordController,
            obscureText: _obscurePassword,
            decoration: InputDecoration(
              labelText: 'Password',
              hintText: 'At least 6 characters',
              prefixIcon: const Icon(Icons.lock_outline_rounded),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscurePassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () {
                  setState(() => _obscurePassword = !_obscurePassword);
                },
                tooltip: _obscurePassword ? 'Show password' : 'Hide password',
              ),
            ),
            onSubmitted: (_) => _handleSubmit(),
          ),
          if (_authMode == AuthMode.login)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: busy
                    ? null
                    : () => _showAvailability(
                        'Password reset is unavailable in this build.',
                      ),
                child: const Text('Forgot password?'),
              ),
            ),

          if (_errorMessage != null) ...[
            const SizedBox(height: 12),
            Text(
              _errorMessage!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],

          const SizedBox(height: 20),
          AdaptiveButton(
            onPressed: _handleSubmit,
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
                      const Text(
                        'Continue with Google',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  void _showAvailability(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

class _AuthModeGroup extends StatelessWidget {
  const _AuthModeGroup({required this.mode, required this.onChanged});

  final AuthMode mode;
  final ValueChanged<AuthMode>? onChanged;

  @override
  Widget build(BuildContext context) {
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
        ..onTap = () => launchUrl(privacy, mode: LaunchMode.externalApplication);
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
