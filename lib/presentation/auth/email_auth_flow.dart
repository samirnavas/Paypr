import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import '../../core/utils/adaptive_page_route.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../domain/repositories/i_auth_repository.dart';
import '../providers/auth_providers.dart';
import 'otp_screen.dart';

enum AuthAddressPurpose { recovery, emailChange, phoneSignIn }

class AuthAddressScreen extends ConsumerStatefulWidget {
  const AuthAddressScreen({
    super.key,
    required this.purpose,
    this.initialAddress = '',
  });

  final AuthAddressPurpose purpose;
  final String initialAddress;

  @override
  ConsumerState<AuthAddressScreen> createState() => _AuthAddressScreenState();
}

class _AuthAddressScreenState extends ConsumerState<AuthAddressScreen> {
  late final _address = TextEditingController(text: widget.initialAddress);
  bool _busy = false;
  String? _error;

  bool get _isPhone => widget.purpose == AuthAddressPurpose.phoneSignIn;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final address = _address.text.trim();
    if (_isPhone
        ? !RegExp(r'^\+[1-9]\d{7,14}$').hasMatch(address)
        : !isValidAuthEmail(address)) {
      setState(() {
        _error = _isPhone
            ? 'Enter your phone number with its country code.'
            : 'Enter a valid email address.';
      });
      return;
    }
    final repository = ref.read(authRepositoryProvider);
    final controller = ref.read(authControllerProvider.notifier);
    final navigator = Navigator.of(context);
    final currentEmail = repository.currentUserEmail;
    final hasCurrentEmail = currentEmail?.isNotEmpty ?? false;
    if (widget.purpose == AuthAddressPurpose.emailChange &&
        address.toLowerCase() == currentEmail?.toLowerCase()) {
      setState(() => _error = 'Enter a different email address.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      late final OtpScreen screen;
      switch (widget.purpose) {
        case AuthAddressPurpose.recovery:
          Future<void> send() =>
              repository.sendEmailCode(address, EmailCodePurpose.recovery);
          await send();
          screen = OtpScreen(
            title: 'Verify recovery code',
            destination: address,
            description:
                'If this email can be used for recovery, a six-digit code was sent to',
            verify: (_, code) async {
              await repository.verifyRecoveryCode(address, code);
              return true;
            },
            resend: send,
          );
        case AuthAddressPurpose.emailChange:
          final pending =
              repository.pendingEmail?.toLowerCase() == address.toLowerCase();
          if (!pending) await repository.requestEmailChange(address);
          screen = OtpScreen(
            title: 'Verify email address',
            destination: hasCurrentEmail ? currentEmail! : address,
            otherDestination: hasCurrentEmail ? address : null,
            codeSent: !pending,
            description: hasCurrentEmail
                ? 'Confirm the change using the codes sent to both addresses. Enter the code for'
                : null,
            verify: (destination, code) => repository.verifyEmailChange(
              destination: destination,
              newEmail: address,
              code: code,
            ),
            resend: () => repository.resendEmailChange(address),
          );
        case AuthAddressPurpose.phoneSignIn:
          Future<void> send() async {
            try {
              await repository.sendOtp(address);
            } on AuthException catch (error) {
              // Use the same response for unknown numbers.
              if (error.code != 'user_not_found') rethrow;
            }
          }
          await send();
          screen = OtpScreen(
            title: 'Verify phone number',
            destination: address,
            editLabel: 'Change phone number',
            verify: (_, code) => controller.verifyPhoneSignIn(address, code),
            resend: send,
          );
      }
      if (!mounted) return;
      final verified = await navigator.push<bool>(
        createAdaptivePageRoute(builder: (_) => screen),
      );
      if (!mounted || verified != true) return;

      switch (widget.purpose) {
        case AuthAddressPurpose.recovery:
          final changed = await navigator.push<bool>(
            createAdaptivePageRoute(
              builder: (_) => NewPasswordScreen(recovery: true, email: address),
            ),
          );
          if (!mounted) return;
          if (changed != true) {
            setState(
              () => _error = 'Request a new code to reset your password.',
            );
            return;
          }
        case AuthAddressPurpose.emailChange:
          if (!hasCurrentEmail) {
            await navigator.push<bool>(
              createAdaptivePageRoute(
                builder: (_) => NewPasswordScreen(email: address),
              ),
            );
          }
        case AuthAddressPurpose.phoneSignIn:
          break;
      }
      if (mounted) navigator.pop(true);
    } catch (error) {
      if (mounted) setState(() => _error = emailAuthError(error));
    } finally {
      if (widget.purpose == AuthAddressPurpose.recovery) {
        await repository.cancelPasswordRecovery();
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = switch (widget.purpose) {
      AuthAddressPurpose.recovery => 'Forgot password',
      AuthAddressPurpose.emailChange => 'Manage email address',
      AuthAddressPurpose.phoneSignIn => 'Sign in with phone',
    };
    final help = switch (widget.purpose) {
      AuthAddressPurpose.recovery =>
        'Enter the email address you use to sign in.',
      AuthAddressPurpose.emailChange =>
        'Enter the address you want to use to sign in.',
      AuthAddressPurpose.phoneSignIn =>
        'Enter the phone number linked to your account.',
    };
    final pending =
        widget.purpose == AuthAddressPurpose.emailChange &&
        ref.read(authRepositoryProvider).pendingEmail?.toLowerCase() ==
            _address.text.trim().toLowerCase();
    return PopScope(
      canPop: !_busy,
      child: AuthFormPage(
        title: title,
        children: [
          Text(help),
          AuthTextField(
            label: _isPhone ? 'Phone number' : 'Email address',
            controller: _address,
            autofocus: true,
            enabled: !_busy,
            keyboardType: _isPhone
                ? TextInputType.phone
                : TextInputType.emailAddress,
            autofillHints: [
              _isPhone ? AutofillHints.telephoneNumber : AutofillHints.email,
            ],
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: _submit,
          ),
          if (_error != null) AuthFormError(_error!),
          AdaptiveButton(
            isLoading: _busy,
            onPressed: _submit,
            child: Text(pending ? 'Continue verification' : 'Send code'),
          ),
        ],
      ),
    );
  }
}

class NewPasswordScreen extends ConsumerStatefulWidget {
  const NewPasswordScreen({
    super.key,
    required this.email,
    this.recovery = false,
  });

  final String email;
  final bool recovery;

  @override
  ConsumerState<NewPasswordScreen> createState() => _NewPasswordScreenState();
}

class _NewPasswordScreenState extends ConsumerState<NewPasswordScreen> {
  final _email = TextEditingController();
  final _current = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  bool _needsCurrentPassword = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _email.text = widget.email;
  }

  @override
  void dispose() {
    _email.dispose();
    _current.dispose();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final password = _password.text;
    final error = password.length < minimumPasswordLength
        ? 'Password must be at least $minimumPasswordLength characters'
        : !hasPasswordUppercase(password)
        ? 'Password must include an uppercase letter'
        : password != _confirmation.text
        ? 'Passwords do not match'
        : _needsCurrentPassword && _current.text.isEmpty
        ? 'Enter your current password.'
        : null;
    if (error != null) {
      setState(() => _error = error);
      return;
    }

    final repository = ref.read(authRepositoryProvider);
    final navigator = Navigator.of(context);
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (widget.recovery) {
        await repository.resetPassword(password);
      } else {
        final current = _needsCurrentPassword ? _current.text : null;
        try {
          await repository.changePassword(password, currentPassword: current);
        } on AuthException catch (error) {
          if (error.code == 'current_password_required') {
            if (mounted) setState(() => _needsCurrentPassword = true);
            return;
          }
          if (error.code != 'reauthentication_needed') rethrow;
          await repository.reauthenticate();
          if (!mounted) return;
          final verified = await navigator.push<bool>(
            createAdaptivePageRoute(
              builder: (_) => OtpScreen(
                title: 'Confirm password change',
                destination: widget.email,
                editLabel: 'Back to password change',
                verify: (_, nonce) async {
                  await repository.changePassword(
                    password,
                    currentPassword: current,
                    nonce: nonce,
                  );
                  return true;
                },
                resend: repository.reauthenticate,
              ),
            ),
          );
          if (verified != true) return;
        }
      }
      if (!mounted) return;
      TextInput.finishAutofillContext();
      navigator.pop(true);
    } catch (error) {
      if (mounted) setState(() => _error = emailAuthError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AutofillGroup(
      onDisposeAction: AutofillContextAction.cancel,
      child: AuthFormPage(
        title: widget.recovery ? 'Reset password' : 'Change password',
        children: [
          AuthTextField(
            label: 'Email address',
            controller: _email,
            readOnly: true,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.username],
          ),
          const Text(
            'Use at least $minimumPasswordLength characters, including an uppercase letter.',
          ),
          if (_needsCurrentPassword)
            AuthTextField(
              label: 'Current password',
              controller: _current,
              enabled: !_busy,
              obscureText: _obscure,
              autofillHints: const [AutofillHints.password],
              textInputAction: TextInputAction.next,
            ),
          AuthTextField(
            key: const Key('new_password_field'),
            label: 'New password',
            controller: _password,
            autofocus: true,
            enabled: !_busy,
            obscureText: _obscure,
            toggleVisibility: () => setState(() => _obscure = !_obscure),
            autofillHints: const [AutofillHints.newPassword],
            textInputAction: TextInputAction.next,
          ),
          AuthTextField(
            key: const Key('confirm_new_password_field'),
            label: 'Confirm new password',
            controller: _confirmation,
            enabled: !_busy,
            obscureText: _obscure,
            autofillHints: const [AutofillHints.newPassword],
            onSubmitted: _submit,
          ),
          if (_error != null) AuthFormError(_error!),
          AdaptiveButton(
            isLoading: _busy,
            onPressed: _submit,
            child: const Text('Save password'),
          ),
        ],
      ),
    ),
  );
}
