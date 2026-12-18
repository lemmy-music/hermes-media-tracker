import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_language.dart';
import '../l10n/app_strings.dart';
import '../services/pocketbase_client.dart';

/// High-level auth state for the UI.
enum AuthStatus {
  /// The persisted session has not been resolved yet.
  unknown,
  signedOut,
  signedIn,
}

/// Minimal, UI-facing auth contract.
///
/// Deliberately abstract: widgets can be exercised in widget tests without a
/// live PocketBase backend (see `test/widget_test.dart`).
///
/// Three ways in:
///  * **Email code** (main flow): [requestEmailCode] mails a 6-digit code,
///    [verifyEmailCode] redeems it for a session — entirely in the current
///    browser/PWA context, no link that could open elsewhere.
///  * **Password** (fallback): [signInWithPassword].
///  * **Registration**: [register] creates the account with email + password
///    (no confirmation link) and signs in right away.
abstract class AuthProvider extends ChangeNotifier {
  AuthStatus get status;

  /// Email of the signed-in user, or `null` when signed out.
  String? get email;

  /// Restores the persisted session. Call once at startup — until it resolves
  /// the [AuthStatus] may stay [AuthStatus.unknown].
  Future<void> init() async {}

  /// Requests a 6-digit sign-in code for [email].
  ///
  /// Returns `null` on success, otherwise a user-facing, localized error
  /// message. Success does **not** sign the user in — the code still has to be
  /// entered via [verifyEmailCode].
  Future<String?> requestEmailCode(String email);

  /// Redeems the code from the most recent [requestEmailCode] call for
  /// [email]. A 6-digit code, valid for 10 minutes.
  ///
  /// Returns `null` on success (the provider then reports the new session),
  /// otherwise a user-facing, localized error message.
  Future<String?> verifyEmailCode({
    required String email,
    required String code,
  });

  /// Signs in with email + password (fallback when the code mail does not
  /// arrive, and the way back in for accounts created before code login).
  ///
  /// Returns `null` on success, otherwise a user-facing, localized error
  /// message.
  Future<String?> signInWithPassword({
    required String email,
    required String password,
  });

  /// Creates an account with [email] and [password] and signs it in.
  ///
  /// PocketBase's default minimum password length is 8 characters. No
  /// confirmation link is involved. Returns `null` on success, otherwise a
  /// user-facing, localized error message.
  Future<String?> register({required String email, required String password});

  /// Signs the current user out (clears the locally stored token; PocketBase
  /// has no server-side logout).
  Future<void> signOut();
}

/// [AuthProvider] backed by PocketBase (collection `iwatched_users`).
///
/// The JWT and the account email are persisted in `SharedPreferences`; there
/// is no server logout, so [signOut] only drops them locally. [init] restores
/// the session: it refreshes the stored token (a 401 clears the session, a
/// network hiccup keeps it so a flaky connection cannot sign the user out).
class PocketBaseAuthProvider extends AuthProvider {
  PocketBaseAuthProvider({
    PocketBaseClient? client,
    AppLanguage Function()? language,
  }) : _client = client ?? PocketBaseClient(),
       _language = language ?? _english;

  static AppLanguage _english() => AppLanguage.en;

  /// `SharedPreferences` keys of the persisted session.
  static const String tokenKey = 'pocketbase_auth_token';
  static const String emailKey = 'pocketbase_auth_email';
  static const String userIdKey = 'pocketbase_auth_user_id';

  final PocketBaseClient _client;

  /// Supplies the UI language for localized error messages — injected by
  /// `main.dart` from the [SettingsProvider], English by default. Kept as a
  /// callback so the provider stays independent of the settings layer.
  final AppLanguage Function() _language;

  AuthStatus _status = AuthStatus.unknown;
  String? _email;

  /// `otpId` returned by the last successful [requestEmailCode]; required by
  /// [verifyEmailCode] (`auth-with-otp` takes the id, not the email).
  String? _pendingOtpId;

  AppStrings get _strings => AppStrings(_language());

  @override
  AuthStatus get status => _status;

  @override
  String? get email => _email;

  @override
  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(tokenKey);
    final storedEmail = prefs.getString(emailKey);
    final storedUserId = prefs.getString(userIdKey);
    if (token == null || token.isEmpty) {
      _apply(null, null, null);
      return;
    }

    try {
      final session = await _client.refresh(token);
      final email = session.email ?? storedEmail;
      final userId = session.userId.isEmpty ? storedUserId : session.userId;
      await _persist(session.token, email, userId, prefs);
      _apply(session.token, email, userId);
    } on PocketBaseException catch (error) {
      if (error.isUnauthorized) {
        await _clearStorage(prefs);
        _apply(null, null, null);
      } else {
        // Server unreachable / 5xx: keep the cached session instead of
        // logging the user out because of a temporary outage.
        _apply(token, storedEmail, storedUserId);
      }
    } catch (_) {
      // Network failure: same tolerance as above.
      _apply(token, storedEmail, storedUserId);
    }
  }

  @override
  Future<String?> requestEmailCode(String email) async {
    try {
      final otpId = await _client.requestOtp(email.trim());
      _pendingOtpId = otpId;
      return null;
    } on PocketBaseException catch (error) {
      return describeAuthError(error, strings: _strings);
    } catch (_) {
      return _strings.authNetworkError;
    }
  }

  @override
  Future<String?> verifyEmailCode({
    required String email,
    required String code,
  }) async {
    final otpId = _pendingOtpId;
    if (otpId == null) {
      // No code was requested in this session (e.g. page reloaded) — the old
      // code cannot be redeemed without its `otpId`.
      return _strings.authCodeExpired;
    }
    try {
      final session = await _client.authWithOtp(otpId: otpId, otp: code.trim());
      _pendingOtpId = null;
      await _establish(session, fallbackEmail: email);
      return null;
    } on PocketBaseException catch (error) {
      return describeAuthError(error, strings: _strings, forCode: true);
    } catch (_) {
      return _strings.authNetworkError;
    }
  }

  @override
  Future<String?> signInWithPassword({
    required String email,
    required String password,
  }) async {
    try {
      final session = await _client.authWithPassword(
        email: email.trim(),
        password: password,
      );
      _pendingOtpId = null;
      await _establish(session, fallbackEmail: email.trim());
      return null;
    } on PocketBaseException catch (error) {
      return describeAuthError(error, strings: _strings);
    } catch (_) {
      return _strings.authNetworkError;
    }
  }

  @override
  Future<String?> register({
    required String email,
    required String password,
  }) async {
    try {
      await _client.register(email: email.trim(), password: password);
    } on PocketBaseException catch (error) {
      return describeAuthError(error, strings: _strings);
    } catch (_) {
      return _strings.authNetworkError;
    }
    // Registration returns the new record without a session — sign in with
    // the credentials that were just accepted (no confirmation link).
    return signInWithPassword(email: email, password: password);
  }

  @override
  Future<void> signOut() async {
    _pendingOtpId = null;
    final prefs = await SharedPreferences.getInstance();
    await _clearStorage(prefs);
    _apply(null, null, null);
  }

  Future<void> _establish(
    PocketBaseSession session, {
    String? fallbackEmail,
  }) async {
    final email = session.email ?? fallbackEmail;
    final prefs = await SharedPreferences.getInstance();
    await _persist(session.token, email, session.userId, prefs);
    _apply(session.token, email, session.userId);
  }

  Future<void> _persist(
    String token,
    String? email,
    String? userId,
    SharedPreferences prefs,
  ) async {
    await prefs.setString(tokenKey, token);
    if (email != null && email.isNotEmpty) {
      await prefs.setString(emailKey, email);
    } else {
      await prefs.remove(emailKey);
    }
    if (userId != null && userId.isNotEmpty) {
      await prefs.setString(userIdKey, userId);
    } else {
      await prefs.remove(userIdKey);
    }
  }

  Future<void> _clearStorage(SharedPreferences prefs) async {
    await prefs.remove(tokenKey);
    await prefs.remove(emailKey);
    await prefs.remove(userIdKey);
  }

  void _apply(String? token, String? email, String? userId) {
    final signedIn = token != null && token.isNotEmpty;
    // Keep the shared client's session in sync: the data layer reads the
    // token and the signed-in record id from it.
    _client.setSession(
      signedIn
          ? PocketBaseSession(token: token, userId: userId ?? '', email: email)
          : null,
    );
    final nextStatus = signedIn ? AuthStatus.signedIn : AuthStatus.signedOut;
    final nextEmail = signedIn ? email : null;
    if (nextStatus == _status && nextEmail == _email) return;
    _status = nextStatus;
    _email = nextEmail;
    notifyListeners();
  }
}

/// Maps a PocketBase failure to a friendly, user-facing message.
///
/// The message is localized with [strings] (English by default) so the login
/// screen can show it in the active language. Kept in one place so code
/// request, code verification, password login and registration share the exact
/// same wording and never drift apart.
///
/// Set [forCode] when the failure came from redeeming an email code: PocketBase
/// answers an invalid/expired OTP with a generic 400 "Failed to authenticate."
/// (no per-field validation data), so that case maps to the code wording
/// instead of the password wording.
String describeAuthError(
  PocketBaseException error, {
  AppStrings strings = const AppStrings(AppLanguage.en),
  bool forCode = false,
}) {
  // A response we could not interpret at all (e.g. missing token in a 200).
  if (error.statusCode == 0) return strings.authGenericError;

  final message = error.message.toLowerCase();

  final isRateLimited =
      error.isRateLimited ||
      message.contains('too many') ||
      message.contains('rate limit');
  if (isRateLimited) return strings.authRateLimited;

  // Per-field validation errors from the record endpoints.
  final emailInfo = error.validationFor('email');
  if (emailInfo != null) {
    if (error.validationCodeFor('email') == 'validation_not_unique') {
      return strings.authEmailInUse;
    }
    return strings.emailInvalid;
  }
  final passwordInfo = error.validationFor('password');
  if (passwordInfo != null) {
    final code = error.validationCodeFor('password');
    if (code == 'validation_length' ||
        code == 'validation_min_text_constraint') {
      return strings.passwordTooShort;
    }
    return strings.authGenericError;
  }
  if (error.validationFor('otp') != null) return strings.authCodeInvalid;

  if (message.contains('expired')) return strings.authCodeExpired;

  // A wrong / expired code comes back as a generic 400.
  if (forCode) return strings.authCodeInvalid;

  // Wrong password (or unknown identity) comes back as 400 "Failed to
  // authenticate." — never reveal which of the two was wrong.
  if (message.contains('failed to authenticate')) {
    return strings.authInvalidCredentials;
  }

  if (message.contains('disabled')) return strings.authSignupsDisabled;

  if (error.isUnauthorized) return strings.authInvalidCredentials;

  return strings.authGenericError;
}
