/// Minimal, dependency-light HTTP client for the PocketBase backend.
///
/// Only the plain REST API is used (no SDK): every request goes through
/// [PocketBaseClient.send], which builds the URL below [baseUrl], encodes JSON
/// and translates PocketBase's error format into a [PocketBaseException].
///
/// The auth endpoints target the dedicated `iwatched_users` auth collection
/// (NOT PocketBase's built-in `users` collection). Phase A only needs auth;
/// the same client will carry the media requests in Phase B.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config/app_config.dart';

/// Auth collection used by the app (NOT the built-in `users` collection).
const String kPocketBaseUsersCollection = 'iwatched_users';

/// A signed-in PocketBase session: the JWT plus the minimal user fields.
class PocketBaseSession {
  const PocketBaseSession({
    required this.token,
    required this.userId,
    this.email,
  });

  /// The auth token sent as `Authorization: <token>` on later requests.
  final String token;

  /// Id of the record in `iwatched_users` (empty when the server omitted it).
  final String userId;

  /// Email of the signed-in record, when the server included it.
  final String? email;
}

/// Error returned by PocketBase (or a protocol/decoding failure).
///
/// PocketBase answers failures with
/// `{"status":400,"message":"...","data":{...}}`; validation errors carry one
/// entry per field inside [data], e.g.
/// `{"email":{"code":"validation_not_unique","message":"..."}}`.
/// [statusCode] is `0` for a response that could not be interpreted.
class PocketBaseException implements Exception {
  const PocketBaseException(
    this.statusCode,
    this.message, {
    this.data = const <String, dynamic>{},
  });

  final int statusCode;
  final String message;
  final Map<String, dynamic> data;

  /// Token missing / invalid / expired (or the record is disabled).
  bool get isUnauthorized => statusCode == 401 || statusCode == 403;

  bool get isRateLimited => statusCode == 429;

  /// The per-field validation entry for [field], if the server sent one.
  Map<String, dynamic>? validationFor(String field) {
    final entry = data[field];
    if (entry is Map) return entry.cast<String, dynamic>();
    return null;
  }

  /// The machine-readable validation code for [field], e.g.
  /// `validation_not_unique` or `validation_length`.
  String? validationCodeFor(String field) {
    final code = validationFor(field)?['code'];
    return code is String ? code : null;
  }

  @override
  String toString() => 'PocketBaseException($statusCode): $message';
}

/// HTTP client for the PocketBase REST API.
///
/// A single instance can be shared; the auth token is passed per request (see
/// `token` on [send]) so the client itself stays stateless.
class PocketBaseClient {
  PocketBaseClient({
    String? baseUrl,
    http.Client? httpClient,
    Duration? timeout,
  }) : this._(
         _normalizeBaseUrl(baseUrl ?? AppConfig.pocketbaseUrl),
         httpClient ?? http.Client(),
         timeout ?? const Duration(seconds: 20),
         httpClient == null,
       );

  PocketBaseClient._(this.baseUrl, this._http, this._timeout, this._ownsHttp);

  /// Backend origin without a trailing slash.
  final String baseUrl;

  final http.Client _http;
  final Duration _timeout;
  final bool _ownsHttp;

  /// Closes the underlying HTTP client when this instance created it.
  void close() {
    if (_ownsHttp) _http.close();
  }

  static String _normalizeBaseUrl(String value) {
    var trimmed = value.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  /// Absolute URL for an API [path] (relative to `/api`, e.g.
  /// `collections/iwatched_users/auth-with-password`).
  Uri apiUri(String path, [Map<String, String>? query]) {
    final normalized = path.startsWith('/') ? path.substring(1) : path;
    final uri = Uri.parse('$baseUrl/api/$normalized');
    if (query == null || query.isEmpty) return uri;
    return uri.replace(queryParameters: query);
  }

  /// Sends a JSON request and returns the decoded JSON object.
  ///
  /// Throws a [PocketBaseException] for any non-2xx response (or an unreadable
  /// success body) and lets transport errors from `http` propagate unchanged.
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
    Map<String, String>? query,
  }) async {
    final request = http.Request(method, apiUri(path, query));
    request.headers['Accept'] = 'application/json';
    if (token != null && token.isNotEmpty) {
      request.headers['Authorization'] = token;
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }

    final streamed = await _http.send(request).timeout(_timeout);
    final response = await http.Response.fromStream(streamed).timeout(_timeout);
    return _decode(response);
  }

  Map<String, dynamic> _decode(http.Response response) {
    final status = response.statusCode;
    Map<String, dynamic>? parsed;
    if (response.body.isNotEmpty) {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) parsed = decoded.cast<String, dynamic>();
      } on FormatException {
        parsed = null;
      }
    }

    if (status >= 200 && status < 300) {
      return parsed ?? <String, dynamic>{};
    }

    final message = (parsed?['message'] as String?)?.trim();
    final data = parsed?['data'];
    throw PocketBaseException(
      status,
      (message == null || message.isEmpty) ? 'HTTP $status' : message,
      data: data is Map
          ? data.cast<String, dynamic>()
          : const <String, dynamic>{},
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // auth (collection `iwatched_users`)
  // ───────────────────────────────────────────────────────────────────────────

  /// Requests a 6-digit sign-in code for [email].
  ///
  /// Returns the `otpId` that must be passed to [authWithOtp]. For an unknown
  /// email PocketBase deliberately answers with a dummy id and sends no mail
  /// (no account enumeration) — that looks identical here.
  Future<String> requestOtp(String email) async {
    final json = await send(
      'POST',
      'collections/$kPocketBaseUsersCollection/request-otp',
      body: <String, dynamic>{'email': email},
    );
    final otpId = json['otpId'];
    if (otpId is! String || otpId.isEmpty) {
      throw const PocketBaseException(0, 'The server returned no OTP id.');
    }
    return otpId;
  }

  /// Redeems the 6-digit [otp] belonging to [otpId] for a session.
  Future<PocketBaseSession> authWithOtp({
    required String otpId,
    required String otp,
  }) async {
    final json = await send(
      'POST',
      'collections/$kPocketBaseUsersCollection/auth-with-otp',
      body: <String, dynamic>{'otpId': otpId, 'otp': otp},
    );
    return _sessionFrom(json);
  }

  /// Signs in with email + password.
  Future<PocketBaseSession> authWithPassword({
    required String email,
    required String password,
  }) async {
    final json = await send(
      'POST',
      'collections/$kPocketBaseUsersCollection/auth-with-password',
      body: <String, dynamic>{'identity': email, 'password': password},
    );
    return _sessionFrom(json);
  }

  /// Creates a new record in `iwatched_users`.
  ///
  /// Registration is public on the server and returns the created record (no
  /// session — sign in afterwards with [authWithPassword]). No confirmation
  /// link is sent; the record is usable immediately.
  Future<Map<String, dynamic>> register({
    required String email,
    required String password,
  }) async {
    return send(
      'POST',
      'collections/$kPocketBaseUsersCollection/records',
      body: <String, dynamic>{
        'email': email,
        'password': password,
        'passwordConfirm': password,
        'emailVisibility': false,
      },
    );
  }

  /// Refreshes [token] and returns a fresh session (new token + record).
  ///
  /// An invalid or expired token yields a 401 [PocketBaseException] with
  /// [PocketBaseException.isUnauthorized] set.
  Future<PocketBaseSession> refresh(String token) async {
    final json = await send(
      'POST',
      'collections/$kPocketBaseUsersCollection/auth-refresh',
      token: token,
    );
    return _sessionFrom(json, fallbackToken: token);
  }

  PocketBaseSession _sessionFrom(
    Map<String, dynamic> json, {
    String? fallbackToken,
  }) {
    final token = (json['token'] as String?) ?? fallbackToken;
    if (token == null || token.isEmpty) {
      throw const PocketBaseException(0, 'The server returned no auth token.');
    }
    final record = json['record'];
    final map = record is Map
        ? record.cast<String, dynamic>()
        : const <String, dynamic>{};
    final email = map['email'];
    return PocketBaseSession(
      token: token,
      userId: (map['id'] as String?) ?? '',
      email: email is String && email.isNotEmpty ? email : null,
    );
  }
}
