import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../providers/auth_providers.dart';

const minimumPasswordLength = 8;
final _emailPattern = RegExp(r'^[^\s@]+@[^\s@.]+(?:\.[^\s@.]+)+$');
final _uppercaseLetter = RegExp(r'[A-Z]');

bool isValidAuthEmail(String email) => _emailPattern.hasMatch(email);
bool hasPasswordUppercase(String password) =>
    _uppercaseLetter.hasMatch(password);

class OtpScreen extends StatefulWidget {
  const OtpScreen({
    super.key,
    required this.title,
    required this.destination,
    required this.verify,
    required this.resend,
    this.otherDestination,
    this.codeSent = true,
    this.editLabel = 'Change email address',
    this.description,
  });

  final String title;
  final String destination;
  final String? otherDestination;
  final bool codeSent;
  final String editLabel;
  final String? description;
  final Future<bool> Function(String destination, String code) verify;
  final Future<void> Function() resend;

  @override
  State<OtpScreen> createState() => _OtpScreenState();
}

class _OtpScreenState extends State<OtpScreen> {
  final _code = TextEditingController();
  final _focus = FocusNode();
  late String _destination = widget.destination;
  late bool _codeSent = widget.codeSent;
  Timer? _timer;
  DateTime? _resendAt;
  bool _busy = false;
  bool _resending = false;
  String? _error;

  int get _secondsLeft {
    final remaining = _resendAt?.difference(DateTime.now()).inMilliseconds ?? 0;
    return remaining <= 0 ? 0 : (remaining / 1000).ceil();
  }

  @override
  void initState() {
    super.initState();
    if (widget.codeSent) _startCountdown();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _code.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _startCountdown() {
    _resendAt = DateTime.now().add(const Duration(seconds: 60));
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_secondsLeft == 0) timer.cancel();
      setState(() {});
    });
  }

  void _switchInbox() {
    final other = widget.otherDestination;
    if (other == null) return;
    _destination = _destination == other ? widget.destination : other;
    _code.clear();
    _error = null;
    _focus.requestFocus();
  }

  Future<void> _run({required bool resend}) async {
    if (_busy || (resend && _secondsLeft > 0)) return;
    if (!resend && _code.text.length != 6) {
      setState(() => _error = 'Enter all six digits.');
      _focus.requestFocus();
      return;
    }

    setState(() {
      _busy = true;
      _resending = resend;
      _error = null;
    });
    try {
      if (resend) {
        await widget.resend();
        if (!mounted) return;
        _code.clear();
        _codeSent = true;
        _startCountdown();
        _focus.requestFocus();
      } else {
        final complete = await widget.verify(_destination, _code.text);
        if (!mounted) return;
        if (complete) {
          if (ModalRoute.of(context)?.isCurrent ?? true) {
            Navigator.of(context).pop(true);
          }
          return;
        }
        _switchInbox();
      }
    } catch (error) {
      if (!mounted) return;
      final message = emailAuthError(error, verifying: !resend);
      if (resend && message.startsWith('Too many requests')) _startCountdown();
      _error = message;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final seconds = _secondsLeft;
    return PopScope(
      canPop: !_busy,
      child: AuthFormPage(
        title: widget.title,
        children: [
          Text(
            widget.description ??
                (_codeSent
                    ? 'Enter the six-digit code sent to'
                    : 'Enter your six-digit code or request a new one for'),
          ),
          Text(_destination, style: Theme.of(context).textTheme.titleMedium),
          AutofillGroup(
            onDisposeAction: AutofillContextAction.cancel,
            child: _OtpCodeField(
              key: const Key('verification_code_field'),
              controller: _code,
              focusNode: _focus,
              enabled: !_busy,
              autofocus: true,
              hasError: _error != null,
              onSubmitted: () => _run(resend: false),
            ),
          ),
          if (_error != null) AuthFormError(_error!),
          AdaptiveButton(
            isLoading: _busy && !_resending,
            onPressed: _busy ? null : () => _run(resend: false),
            child: const Text('Verify'),
          ),
          AdaptiveButton(
            type: AdaptiveButtonType.text,
            isLoading: _busy && _resending,
            onPressed: _busy || seconds > 0 ? null : () => _run(resend: true),
            child: Text(
              seconds > 0 ? 'Resend code in ${seconds}s' : 'Resend code',
            ),
          ),
          if (widget.otherDestination != null)
            AdaptiveButton(
              type: AdaptiveButtonType.text,
              onPressed: _busy ? null : () => setState(_switchInbox),
              child: const Text('Use code from the other address'),
            ),
          AdaptiveButton(
            type: AdaptiveButtonType.text,
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(widget.editLabel),
          ),
        ],
      ),
    );
  }
}

class _OtpCodeField extends StatelessWidget {
  const _OtpCodeField({
    super.key,
    required this.controller,
    required this.focusNode,
    this.enabled = true,
    this.autofocus = false,
    this.hasError = false,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool enabled;
  final bool autofocus;
  final bool hasError;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final primary = isIos ? CupertinoTheme.of(context).primaryColor : colors.primary;
    final formatters = <TextInputFormatter>[
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(6),
    ];

    final hiddenStyle = const TextStyle(
      color: Colors.transparent,
      fontSize: 1,
    );

    final inputWidget = isIos
        ? CupertinoTextField(
            controller: controller,
            focusNode: focusNode,
            enabled: enabled,
            autofocus: autofocus,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.oneTimeCode],
            inputFormatters: formatters,
            style: hiddenStyle,
            cursorColor: Colors.transparent,
            showCursor: false,
            enableInteractiveSelection: false,
            decoration: const BoxDecoration(color: Colors.transparent),
            onSubmitted: (_) => onSubmitted?.call(),
          )
        : TextField(
            controller: controller,
            focusNode: focusNode,
            enabled: enabled,
            autofocus: autofocus,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.oneTimeCode],
            inputFormatters: formatters,
            style: hiddenStyle,
            cursorColor: Colors.transparent,
            showCursor: false,
            enableInteractiveSelection: false,
            decoration: const InputDecoration(
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              errorBorder: InputBorder.none,
              focusedErrorBorder: InputBorder.none,
              contentPadding: EdgeInsets.zero,
              fillColor: Colors.transparent,
              filled: false,
            ),
            onSubmitted: (_) => onSubmitted?.call(),
          );

    return Semantics(
      label: 'Verification code',
      textField: true,
      child: Stack(
        alignment: Alignment.center,
        children: [
          IgnorePointer(
            child: ListenableBuilder(
              listenable: Listenable.merge([controller, focusNode]),
              builder: (context, _) {
                final text = controller.text;
                final focused = focusNode.hasFocus;
                final activeIndex = text.length.clamp(0, 5);
                return Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 8,
                  children: List.generate(6, (index) {
                    final digit = index < text.length ? text[index] : '';
                    final isActive = focused && index == activeIndex;
                    final isFilled = digit.isNotEmpty;
                    final borderColor = hasError
                        ? colors.error
                        : isActive
                        ? primary
                        : isFilled
                        ? primary.withValues(alpha: 0.5)
                        : colors.outlineVariant;
                    final fillColor = isActive
                        ? primary.withValues(alpha: 0.08)
                        : isFilled
                        ? colors.surfaceContainerHighest.withValues(alpha: 0.5)
                        : colors.surfaceContainerLow;
                    return Expanded(
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: AnimatedContainer(
                          duration: AppMotion.fast,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: fillColor,
                            borderRadius: BorderRadius.circular(isIos ? 10 : 12),
                            border: Border.all(
                              color: borderColor,
                              width: isActive ? 2 : 1.2,
                            ),
                          ),
                          child: Text(
                            digit,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                );
              },
            ),
          ),
          Positioned.fill(child: inputWidget),
        ],
      ),
    );
  }
}

class AuthFormPage extends StatelessWidget {
  const AuthFormPage({super.key, required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => AdaptiveScaffold(
    title: title,
    body: SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              spacing: 16,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    ),
  );
}

class AuthFormError extends StatelessWidget {
  const AuthFormError(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      message,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );
}

class AuthTextField extends StatelessWidget {
  const AuthTextField({
    super.key,
    required this.label,
    required this.controller,
    this.focusNode,
    this.enabled = true,
    this.readOnly = false,
    this.autofocus = false,
    this.obscureText = false,
    this.toggleVisibility,
    this.icon,
    this.keyboardType,
    this.textCapitalization = TextCapitalization.none,
    this.textInputAction = TextInputAction.done,
    this.autofillHints,
    this.inputFormatters,
    this.onChanged,
    this.onSubmitted,
  });

  final String label;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool enabled;
  final bool readOnly;
  final bool autofocus;
  final bool obscureText;
  final VoidCallback? toggleVisibility;
  final IconData? icon;
  final TextInputType? keyboardType;
  final TextCapitalization textCapitalization;
  final TextInputAction textInputAction;
  final Iterable<String>? autofillHints;
  final List<TextInputFormatter>? inputFormatters;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final visibilityLabel = obscureText ? 'Show password' : 'Hide password';
    if (AdaptiveThemeHelper.isIos(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          ExcludeSemantics(child: Text(label)),
          Semantics(
            label: label,
            child: CupertinoTextField(
              controller: controller,
              focusNode: focusNode,
              enabled: enabled,
              readOnly: readOnly,
              autofocus: autofocus,
              obscureText: obscureText,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: keyboardType,
              textCapitalization: textCapitalization,
              textInputAction: textInputAction,
              autofillHints: autofillHints,
              inputFormatters: inputFormatters,
              padding: const EdgeInsets.all(14),
              onChanged: onChanged,
              onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
              suffix: toggleVisibility == null
                  ? null
                  : CupertinoButton(
                      onPressed: enabled ? toggleVisibility : null,
                      minimumSize: const Size.square(48),
                      padding: EdgeInsets.zero,
                      child: Icon(
                        obscureText
                            ? CupertinoIcons.eye
                            : CupertinoIcons.eye_slash,
                        semanticLabel: visibilityLabel,
                      ),
                    ),
            ),
          ),
        ],
      );
    }
    return TextField(
      controller: controller,
      focusNode: focusNode,
      enabled: enabled,
      readOnly: readOnly,
      autofocus: autofocus,
      obscureText: obscureText,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: keyboardType,
      textCapitalization: textCapitalization,
      textInputAction: textInputAction,
      autofillHints: autofillHints,
      inputFormatters: inputFormatters,
      onChanged: onChanged,
      onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: icon == null ? null : Icon(icon),
        suffixIcon: toggleVisibility == null
            ? null
            : IconButton(
                onPressed: enabled ? toggleVisibility : null,
                tooltip: visibilityLabel,
                icon: Icon(
                  obscureText
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
              ),
      ),
    );
  }
}
