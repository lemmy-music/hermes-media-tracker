import 'dart:math';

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
/// One way in: [requestEmailCode] makes sure the account exists and mails a
/// 6-digit code, [verifyEmailCode] redeems it for a session — entirely in the
/// current browser/PWA context, no password and no link that could open
/// elsewhere. A new address becomes an account automatically once the code is
/// confirmed.
abstract class AuthProvider extends ChangeNotifier {
  AuthStatus get status;

  /// Email of the signed-in user, or `null` when signed out.
  String? get email;

  /// Restores the persisted session. Call once at startup — until it resolves
  /// the [AuthStatus] may stay [AuthStatus.unknown].
  Future<void> init() async {}

  /// Requests a 6-digit sign-in code for [email].
  ///
  /// Creates the account first if the address is new (tolerating "already
  /// exists" / rate-limit responses), then asks PocketBase to mail the code.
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
    final trimmed = email.trim();
    // PocketBase requires `password` + `passwordConfirm` when creating a
    // record, even though password login is disabled. The app never shows or
    // uses this random secret — the account is entered via the emailed code
    // only, and stays unusable until the record is verified.
    try {
      await _client.register(email: trimmed, password: _generatePassword());
    } on PocketBaseException {
      // The account may already exist (400 `validation_not_unique`), the
      // create may be rate limited (429) or rejected for another reason. All
      // of these are harmless here: `request-otp` below decides whether the
      // flow can continue.
    } catch (_) {
      // Transport failure: let the OTP request surface the network error.
    }
    try {
      final otpId = await _client.requestOtp(trimmed);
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
      final session = await _client.authWithOtp(
        otpId: otpId,
        code: code.trim(),
      );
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

/// Generates a random 32-character password (`[A-Za-z0-9]`) for the implicit
/// account creation. Never shown to the user and never reused.
String _generatePassword() {
  const alphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  final random = Random.secure();
  return List<String>.generate(
    32,
    (_) => alphabet[random.nextInt(alphabet.length)],
  ).join();
}

/// Maps a PocketBase failure to a friendly, user-facing message.
///
/// The message is localized with [strings] (English by default) so the login
/// screen can show it in the active language. Kept in one place so code
/// request and code verification share the exact same wording and never drift
/// apart.
///
/// Set [forCode] when the failure came from redeeming an email code: PocketBase
/// answers an invalid/expired OTP with a generic 400 (no per-field validation
/// data), so that case maps to the code wording.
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

  // Per-field validation errors from the request endpoints.
  if (error.validationFor('email') != null) return strings.emailInvalid;
  if (error.validationFor('otp') != null) return strings.authCodeInvalid;

  // PocketBase answers a wrong and an expired code with the same message
  // ("Invalid or expired OTP.") — treat that as an invalid code and only use
  // the explicit expiry wording when the server names expiry alone.
  if (message.contains('invalid or expired')) return strings.authCodeInvalid;
  if (message.contains('expired')) return strings.authCodeExpired;

  // A wrong / expired code comes back as a generic 400.
  if (forCode) return strings.authCodeInvalid;

  return strings.authGenericError;
}
