import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/app_strings.dart';
import '../providers/auth_provider.dart';

/// The three ways to get into the app.
enum _LoginMode {
  /// Default: a 6-digit code mailed to the address (no password, no link that
  /// could open in a different browser context).
  code,

  /// Fallback: email + password.
  password,

  /// Create an account with email + password (no confirmation link).
  register,
}

/// Signs the user in with a **6-digit email code** (main flow), with
/// **email + password** as a fallback, or lets them **create an account**.
///
/// The code flow has two views: the email form, and — once a code has been
/// requested — a confirmation view with a numeric code field, a resend action
/// (30 s cooldown) and a way back to another address.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  /// Intentionally permissive — the server is the real authority.
  static final RegExp _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  /// Seconds the "resend" action stays disabled after a send.
  static const int _resendCooldownSeconds = 30;

  /// PocketBase's default minimum password length.
  static const int _minPasswordLength = 8;

  /// Length of the emailed one-time code.
  static const int _codeLength = 6;

  final _codeEmailFormKey = GlobalKey<FormState>();
  final _passwordFormKey = GlobalKey<FormState>();
  final _registerFormKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();

  _LoginMode _mode = _LoginMode.code;
  bool _sending = false;
  bool _verifying = false;
  bool _submitting = false;
  String? _error;
  String? _codeError;

  /// Set once a sign-in code has been requested for this address.
  String? _sentTo;

  /// Remaining seconds of the resend cooldown (0 == ready).
  int _resendCooldown = 0;
  Timer? _cooldownTimer;

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _emailController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  /// Whether the code field holds a complete 6-digit code.
  bool get _canSubmit => _codeController.text.length == _codeLength;

  String? _validateEmail(String? value, AppStrings strings) {
    final email = value?.trim() ?? '';
    if (email.isEmpty) return strings.emailRequired;
    if (!_emailPattern.hasMatch(email)) return strings.emailInvalid;
    return null;
  }

  String? _validatePassword(
    String? value,
    AppStrings strings, {
    bool requireLength = false,
  }) {
    final password = value ?? '';
    if (password.isEmpty) return strings.passwordRequired;
    if (requireLength && password.length < _minPasswordLength) {
      return strings.passwordTooShort;
    }
    return null;
  }

  Future<void> _requestCode() async {
    final form = _codeEmailFormKey.currentState;
    if (form == null || !form.validate()) return;

    // Read the provider *before* awaiting so no BuildContext is used across
    // an async gap.
    final auth = context.read<AuthProvider>();
    final email = _emailController.text.trim();

    setState(() {
      _sending = true;
      _error = null;
    });

    final error = await auth.requestEmailCode(email);

    if (!mounted) return;
    setState(() {
      _sending = false;
      if (error == null) {
        _sentTo = email;
        _codeError = null;
        _codeController.clear();
      } else {
        _error = error;
      }
    });
    if (error == null) _startResendCooldown();
  }

  Future<void> _verify() async {
    final auth = context.read<AuthProvider>();
    final strings = context.stringsRead;
    final email = _sentTo;
    if (email == null) return;

    // Reached on Enter with too few digits in the field — the button itself
    // stays disabled for incomplete input.
    if (!_canSubmit) {
      setState(() => _codeError = strings.authInputInvalid);
      return;
    }

    setState(() {
      _verifying = true;
      _codeError = null;
    });

    final error = await auth.verifyEmailCode(
      email: email,
      code: _codeController.text.trim(),
    );

    // On success the provider notifies the AuthGate, which swaps the screen
    // out from under us — guard the state write either way.
    if (!mounted) return;
    setState(() {
      _verifying = false;
      _codeError = error;
    });
  }

  Future<void> _resend() async {
    if (_resendCooldown > 0 || _sending) return;
    final auth = context.read<AuthProvider>();
    final email = _sentTo;
    if (email == null) return;

    setState(() {
      _sending = true;
      _codeError = null;
    });

    final error = await auth.requestEmailCode(email);

    if (!mounted) return;
    setState(() {
      _sending = false;
      if (error != null) _codeError = error;
    });
    if (error == null) _startResendCooldown();
  }

  Future<void> _signInWithPassword() async {
    final form = _passwordFormKey.currentState;
    if (form == null || !form.validate()) return;

    final auth = context.read<AuthProvider>();
    final email = _emailController.text.trim();

    setState(() {
      _submitting = true;
      _error = null;
    });

    final error = await auth.signInWithPassword(
      email: email,
      password: _passwordController.text,
    );

    if (!mounted) return;
    setState(() {
      _submitting = false;
      _error = error;
    });
  }

  Future<void> _register() async {
    final form = _registerFormKey.currentState;
    if (form == null || !form.validate()) return;

    final auth = context.read<AuthProvider>();
    final email = _emailController.text.trim();

    setState(() {
      _submitting = true;
      _error = null;
    });

    final error = await auth.register(
      email: email,
      password: _passwordController.text,
    );

    if (!mounted) return;
    setState(() {
      _submitting = false;
      _error = error;
    });
  }

  void _startResendCooldown() {
    _cooldownTimer?.cancel();
    setState(() => _resendCooldown = _resendCooldownSeconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _resendCooldown -= 1;
        if (_resendCooldown <= 0) {
          _resendCooldown = 0;
          timer.cancel();
        }
      });
    });
  }

  void _useDifferentEmail() {
    _cooldownTimer?.cancel();
    setState(() {
      _sentTo = null;
      _error = null;
      _codeError = null;
      _resendCooldown = 0;
      _codeController.clear();
    });
  }

  void _setMode(_LoginMode mode) {
    if (_mode == mode && _sentTo == null) return;
    _cooldownTimer?.cancel();
    setState(() {
      _mode = mode;
      _sentTo = null;
      _error = null;
      _codeError = null;
      _sending = false;
      _verifying = false;
      _submitting = false;
      _resendCooldown = 0;
      _codeController.clear();
      _passwordController.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // The default lets the keyboard shrink the viewport; the inner
      // SingleChildScrollView then keeps the code field reachable on phones.
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _buildContent(context),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    switch (_mode) {
      case _LoginMode.password:
        return _buildPasswordForm(context);
      case _LoginMode.register:
        return _buildRegisterForm(context);
      case _LoginMode.code:
        return _sentTo == null
            ? _buildEmailForm(context)
            : _buildCodeStep(context);
    }
  }

  /// Icon, app title and tagline shared by the entry views.
  List<Widget> _buildIntro(BuildContext context, {String? subtitle}) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final strings = context.strings;

    return [
      Icon(Icons.movie_filter_outlined, size: 64, color: cs.primary),
      const SizedBox(height: 20),
      Text(
        strings.appTitle,
        style: theme.textTheme.headlineSmall?.copyWith(
          fontWeight: FontWeight.bold,
        ),
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 8),
      Text(
        subtitle ?? strings.loginTagline,
        style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 32),
    ];
  }

  Widget _buildEmailForm(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final strings = context.strings;

    return Form(
      key: _codeEmailFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ..._buildIntro(context),
          TextFormField(
            key: const Key('login-email-field'),
            controller: _emailController,
            enabled: !_sending,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.email],
            decoration: InputDecoration(
              labelText: strings.emailAddress,
              hintText: strings.emailHint,
              prefixIcon: const Icon(Icons.mail_outline),
              border: const OutlineInputBorder(),
            ),
            validator: (value) => _validateEmail(value, strings),
            onFieldSubmitted: (_) => _sending ? null : _requestCode(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            _MessageBox(
              icon: Icons.error_outline,
              message: _error!,
              background: cs.errorContainer,
              foreground: cs.onErrorContainer,
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const Key('login-send-code'),
            onPressed: _sending ? null : _requestCode,
            icon: _sending
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send_outlined),
            label: Text(_sending ? strings.sending : strings.sendCode),
          ),
          const SizedBox(height: 16),
          Text(
            strings.codeLoginDetails,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          OutlinedButton.icon(
            key: const Key('login-mode-password'),
            onPressed: _sending ? null : () => _setMode(_LoginMode.password),
            icon: const Icon(Icons.password_outlined),
            label: Text(strings.loginWithPassword),
          ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            children: [
              Text(
                strings.noAccountYet,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              TextButton(
                key: const Key('login-mode-register'),
                onPressed: _sending
                    ? null
                    : () => _setMode(_LoginMode.register),
                child: Text(strings.createAccount),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCodeStep(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final strings = context.strings;
    final sentTo = _sentTo!;
    final canResend = _resendCooldown == 0 && !_sending;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(Icons.mark_email_read_outlined, size: 64, color: cs.primary),
        const SizedBox(height: 20),
        Text(
          strings.checkInbox,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.bold,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 12),
        Text(
          strings.sentCodeTo(sentTo),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: cs.onSurfaceVariant,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        _MessageBox(
          icon: Icons.info_outline,
          message: strings.codeInputHint,
          background: cs.surfaceContainerHighest,
          foreground: cs.onSurfaceVariant,
        ),
        const SizedBox(height: 20),
        TextField(
          key: const Key('login-code-field'),
          controller: _codeController,
          enabled: !_verifying,
          autofocus: true,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          autocorrect: false,
          enableSuggestions: false,
          maxLength: _codeLength,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(_codeLength),
          ],
          autofillHints: const [AutofillHints.oneTimeCode],
          decoration: InputDecoration(
            labelText: strings.codeLabel,
            hintText: strings.codeHint,
            prefixIcon: const Icon(Icons.pin_outlined),
            border: const OutlineInputBorder(),
            counterText: '',
          ),
          onChanged: (_) => setState(() => _codeError = null),
          onSubmitted: (_) {
            if (!_verifying) _verify();
          },
        ),
        if (_codeError != null) ...[
          const SizedBox(height: 16),
          _MessageBox(
            icon: Icons.error_outline,
            message: _codeError!,
            background: cs.errorContainer,
            foreground: cs.onErrorContainer,
          ),
        ],
        const SizedBox(height: 20),
        FilledButton.icon(
          key: const Key('login-sign-in'),
          onPressed: (_canSubmit && !_verifying) ? _verify : null,
          icon: _verifying
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.login_outlined),
          label: Text(_verifying ? strings.checkingCode : strings.signIn),
        ),
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            TextButton.icon(
              key: const Key('login-resend'),
              onPressed: canResend ? _resend : null,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(
                _resendCooldown > 0
                    ? strings.resendInSeconds(_resendCooldown)
                    : strings.resendEmail,
              ),
            ),
            TextButton.icon(
              onPressed: _verifying ? null : _useDifferentEmail,
              icon: const Icon(Icons.arrow_back, size: 18),
              label: Text(strings.useDifferentEmail),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          strings.codeExpiryNote,
          style: theme.textTheme.bodySmall?.copyWith(
            color: cs.onSurfaceVariant,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildPasswordForm(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final strings = context.strings;

    return Form(
      key: _passwordFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ..._buildIntro(context),
          TextFormField(
            key: const Key('login-email-field'),
            controller: _emailController,
            enabled: !_submitting,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.email],
            decoration: InputDecoration(
              labelText: strings.emailAddress,
              hintText: strings.emailHint,
              prefixIcon: const Icon(Icons.mail_outline),
              border: const OutlineInputBorder(),
            ),
            validator: (value) => _validateEmail(value, strings),
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('login-password-field'),
            controller: _passwordController,
            enabled: !_submitting,
            obscureText: true,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.password],
            decoration: InputDecoration(
              labelText: strings.passwordLabel,
              hintText: strings.passwordHint,
              prefixIcon: const Icon(Icons.lock_outline),
              border: const OutlineInputBorder(),
            ),
            validator: (value) => _validatePassword(value, strings),
            onFieldSubmitted: (_) {
              if (!_submitting) _signInWithPassword();
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            _MessageBox(
              icon: Icons.error_outline,
              message: _error!,
              background: cs.errorContainer,
              foreground: cs.onErrorContainer,
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const Key('login-password-submit'),
            onPressed: _submitting ? null : _signInWithPassword,
            icon: _submitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.login_outlined),
            label: Text(_submitting ? strings.signingIn : strings.signIn),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            key: const Key('login-mode-code'),
            onPressed: _submitting ? null : () => _setMode(_LoginMode.code),
            icon: const Icon(Icons.mail_outline, size: 18),
            label: Text(strings.loginWithCode),
          ),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            children: [
              Text(
                strings.noAccountYet,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              TextButton(
                key: const Key('login-mode-register'),
                onPressed: _submitting
                    ? null
                    : () => _setMode(_LoginMode.register),
                child: Text(strings.createAccount),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRegisterForm(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final strings = context.strings;

    return Form(
      key: _registerFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ..._buildIntro(context, subtitle: strings.registerDetails),
          TextFormField(
            key: const Key('login-email-field'),
            controller: _emailController,
            enabled: !_submitting,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.email],
            decoration: InputDecoration(
              labelText: strings.emailAddress,
              hintText: strings.emailHint,
              prefixIcon: const Icon(Icons.mail_outline),
              border: const OutlineInputBorder(),
            ),
            validator: (value) => _validateEmail(value, strings),
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('login-password-field'),
            controller: _passwordController,
            enabled: !_submitting,
            obscureText: true,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.newPassword],
            decoration: InputDecoration(
              labelText: strings.passwordLabel,
              hintText: strings.passwordHint,
              prefixIcon: const Icon(Icons.lock_outline),
              border: const OutlineInputBorder(),
            ),
            validator: (value) =>
                _validatePassword(value, strings, requireLength: true),
            onFieldSubmitted: (_) {
              if (!_submitting) _register();
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            _MessageBox(
              icon: Icons.error_outline,
              message: _error!,
              background: cs.errorContainer,
              foreground: cs.onErrorContainer,
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const Key('login-register-submit'),
            onPressed: _submitting ? null : _register,
            icon: _submitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.person_add_alt_1_outlined),
            label: Text(
              _submitting ? strings.registering : strings.createAccount,
            ),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            key: const Key('login-mode-code'),
            onPressed: _submitting ? null : () => _setMode(_LoginMode.code),
            icon: const Icon(Icons.arrow_back, size: 18),
            label: Text(strings.backToSignIn),
          ),
        ],
      ),
    );
  }
}

/// Small rounded callout used for hints and errors.
class _MessageBox extends StatelessWidget {
  const _MessageBox({
    required this.icon,
    required this.message,
    required this.background,
    required this.foreground,
  });

  final IconData icon;
  final String message;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: foreground),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}
