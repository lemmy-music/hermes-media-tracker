import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:media_tracker/l10n/app_language.dart';
import 'package:media_tracker/l10n/app_strings.dart';
import 'package:media_tracker/providers/auth_provider.dart';
import 'package:media_tracker/services/pocketbase_client.dart';

const _de = AppStrings(AppLanguage.de);
const _base = 'https://pb.example';

Map<String, dynamic> _authBody({
  String email = 'daniel@example.com',
}) => <String, dynamic>{
  'token': 'jwt-token',
  'record': <String, dynamic>{'id': 'rec-1', 'email': email, 'verified': false},
};

Map<String, dynamic> _errorBody({
  int status = 400,
  String message = 'Failed to authenticate.',
  Map<String, dynamic> data = const <String, dynamic>{},
}) => <String, dynamic>{'status': status, 'message': message, 'data': data};

http.Response _response(
  http.Request request,
  Map<String, dynamic> body, {
  int status = 200,
}) => http.Response(
  jsonEncode(body),
  status,
  request: request,
  headers: <String, String>{'content-type': 'application/json'},
);

PocketBaseAuthProvider _provider(
  List<http.Request> requests,
  Future<http.Response> Function(http.Request request) handler, {
  AppLanguage language = AppLanguage.en,
}) {
  final client = PocketBaseClient(
    baseUrl: _base,
    httpClient: MockClient((request) async {
      requests.add(request);
      return handler(request);
    }),
  );
  final auth = PocketBaseAuthProvider(client: client, language: () => language);
  addTearDown(auth.dispose);
  return auth;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('describeAuthError', () {
    test('explains rate limiting', () {
      const error = PocketBaseException(429, 'Too many requests.');

      expect(describeAuthError(error), contains('Too many requests'));
      expect(describeAuthError(error, strings: _de), _de.authRateLimited);
    });

    test('maps an already-used email to the email-in-use message', () {
      const error = PocketBaseException(
        400,
        'Failed to create record.',
        data: <String, dynamic>{
          'email': <String, dynamic>{
            'code': 'validation_not_unique',
            'message': 'The email is invalid or already in use.',
          },
        },
      );

      expect(describeAuthError(error), contains('already exists'));
      expect(describeAuthError(error, strings: _de), _de.authEmailInUse);
    });

    test('maps a too-short password to the password message', () {
      const error = PocketBaseException(
        400,
        'Failed to create record.',
        data: <String, dynamic>{
          'password': <String, dynamic>{
            'code': 'validation_length',
            'message': 'Must be at least 8 characters.',
          },
        },
      );

      expect(describeAuthError(error), contains('8 characters'));
      expect(describeAuthError(error, strings: _de), _de.passwordTooShort);
    });

    test('maps an invalid email format to the email message', () {
      const error = PocketBaseException(
        400,
        'Failed to create record.',
        data: <String, dynamic>{
          'email': <String, dynamic>{
            'code': 'validation_is_email',
            'message': 'Must be a valid email address.',
          },
        },
      );

      expect(describeAuthError(error), contains('valid email'));
      expect(describeAuthError(error, strings: _de), _de.emailInvalid);
    });

    test('localizes code vs password authentication failures', () {
      const failure = PocketBaseException(400, 'Failed to authenticate.');

      expect(
        describeAuthError(failure, strings: _de),
        _de.authInvalidCredentials,
      );
      expect(
        describeAuthError(failure, strings: _de, forCode: true),
        _de.authCodeInvalid,
      );
    });

    test('localizes an expired code', () {
      const expired = PocketBaseException(400, 'The OTP has expired.');

      expect(
        describeAuthError(expired, strings: _de, forCode: true),
        _de.authCodeExpired,
      );
    });

    test('always returns a localized non-empty fallback', () {
      const unknown = PocketBaseException(500, 'Something odd happened.');
      const unreadable = PocketBaseException(0, 'No token.');

      expect(describeAuthError(unknown, strings: _de), _de.authGenericError);
      expect(describeAuthError(unreadable, strings: _de), _de.authGenericError);
    });
  });

  group('PocketBaseAuthProvider — email code', () {
    test('requests a code and redeems it with the returned otpId', () async {
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        if (request.url.path.endsWith('/request-otp')) {
          return _response(request, <String, dynamic>{'otpId': 'otp-42'});
        }
        if (request.url.path.endsWith('/auth-with-otp')) {
          return _response(request, _authBody());
        }
        return _response(request, _errorBody(), status: 404);
      });

      final requestError = await auth.requestEmailCode('daniel@example.com');
      expect(requestError, isNull);
      expect(auth.status, isNot(AuthStatus.signedIn));

      final verifyError = await auth.verifyEmailCode(
        email: 'daniel@example.com',
        code: '123456',
      );
      expect(verifyError, isNull);
      expect(auth.status, AuthStatus.signedIn);
      expect(auth.email, 'daniel@example.com');

      final otpRequest = requests.firstWhere(
        (r) => r.url.path.endsWith('/request-otp'),
      );
      expect(otpRequest.method, 'POST');
      expect(
        otpRequest.url.toString(),
        'https://pb.example/api/collections/iwatched_users/request-otp',
      );
      expect(jsonDecode(otpRequest.body), <String, dynamic>{
        'email': 'daniel@example.com',
      });

      final otpVerify = requests.firstWhere(
        (r) => r.url.path.endsWith('/auth-with-otp'),
      );
      expect(otpVerify.method, 'POST');
      expect(jsonDecode(otpVerify.body), <String, dynamic>{
        'otpId': 'otp-42',
        'otp': '123456',
      });

      // The session is persisted for the next start.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PocketBaseAuthProvider.tokenKey), 'jwt-token');
      expect(
        prefs.getString(PocketBaseAuthProvider.emailKey),
        'daniel@example.com',
      );
    });

    test('without a requested code it asks for a new one', () async {
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        return _response(request, _authBody());
      }, language: AppLanguage.de);

      final error = await auth.verifyEmailCode(
        email: 'daniel@example.com',
        code: '123456',
      );

      expect(error, _de.authCodeExpired);
      expect(requests, isEmpty);
    });

    test('a wrong code returns the localized code error', () async {
      final auth = _provider(<http.Request>[], (request) async {
        if (request.url.path.endsWith('/request-otp')) {
          return _response(request, <String, dynamic>{'otpId': 'otp-1'});
        }
        return _response(
          request,
          _errorBody(status: 400, message: 'Failed to authenticate.'),
          status: 400,
        );
      }, language: AppLanguage.de);

      await auth.requestEmailCode('daniel@example.com');
      final error = await auth.verifyEmailCode(
        email: 'daniel@example.com',
        code: '000000',
      );

      expect(error, _de.authCodeInvalid);
      expect(auth.status, isNot(AuthStatus.signedIn));
    });

    test('catches a network failure when requesting a code', () async {
      final auth = _provider(
        <http.Request>[],
        (request) => throw http.ClientException('offline', request.url),
        language: AppLanguage.de,
      );

      final error = await auth.requestEmailCode('daniel@example.com');

      expect(error, _de.authNetworkError);
    });
  });

  group('PocketBaseAuthProvider — password login', () {
    test('signs in with email + password', () async {
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        return _response(request, _authBody());
      });

      final error = await auth.signInWithPassword(
        email: 'daniel@example.com',
        password: 'secret-password',
      );

      expect(error, isNull);
      expect(auth.status, AuthStatus.signedIn);
      expect(auth.email, 'daniel@example.com');

      final login = requests.singleWhere(
        (r) => r.url.path.endsWith('/auth-with-password'),
      );
      expect(login.method, 'POST');
      expect(jsonDecode(login.body), <String, dynamic>{
        'identity': 'daniel@example.com',
        'password': 'secret-password',
      });
    });

    test('wrong credentials return the localized error', () async {
      final auth = _provider(
        <http.Request>[],
        (request) async => _response(
          request,
          _errorBody(status: 400, message: 'Failed to authenticate.'),
          status: 400,
        ),
        language: AppLanguage.de,
      );

      final error = await auth.signInWithPassword(
        email: 'daniel@example.com',
        password: 'wrong',
      );

      expect(error, _de.authInvalidCredentials);
      expect(auth.status, isNot(AuthStatus.signedIn));
    });

    test('maps a rate limit response', () async {
      final auth = _provider(
        <http.Request>[],
        (request) async => _response(
          request,
          _errorBody(status: 429, message: 'Too many requests.'),
          status: 429,
        ),
        language: AppLanguage.de,
      );

      final error = await auth.signInWithPassword(
        email: 'daniel@example.com',
        password: 'secret-password',
      );

      expect(error, _de.authRateLimited);
    });
  });

  group('PocketBaseAuthProvider — registration', () {
    test('creates the account and signs in right away', () async {
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        if (request.url.path.endsWith('/records')) {
          return _response(request, <String, dynamic>{
            'id': 'rec-1',
            'email': 'new@example.com',
            'verified': false,
          });
        }
        return _response(request, _authBody(email: 'new@example.com'));
      });

      final error = await auth.register(
        email: 'new@example.com',
        password: 'secret-password',
      );

      expect(error, isNull);
      expect(auth.status, AuthStatus.signedIn);
      expect(auth.email, 'new@example.com');

      final create = requests.firstWhere(
        (r) => r.url.path.endsWith('/records'),
      );
      expect(create.method, 'POST');
      expect(jsonDecode(create.body), <String, dynamic>{
        'email': 'new@example.com',
        'password': 'secret-password',
        'passwordConfirm': 'secret-password',
        'emailVisibility': false,
      });

      final login = requests.singleWhere(
        (r) => r.url.path.endsWith('/auth-with-password'),
      );
      expect(jsonDecode(login.body)['identity'], 'new@example.com');
    });

    test('reports an already-used email without signing in', () async {
      final requests = <http.Request>[];
      final auth = _provider(
        requests,
        (request) async => _response(
          request,
          _errorBody(
            status: 400,
            message: 'Failed to create record.',
            data: <String, dynamic>{
              'email': <String, dynamic>{
                'code': 'validation_not_unique',
                'message': 'The email is invalid or already in use.',
              },
            },
          ),
          status: 400,
        ),
        language: AppLanguage.de,
      );

      final error = await auth.register(
        email: 'daniel@example.com',
        password: 'secret-password',
      );

      expect(error, _de.authEmailInUse);
      expect(auth.status, isNot(AuthStatus.signedIn));
      expect(
        requests.where((r) => r.url.path.endsWith('/auth-with-password')),
        isEmpty,
      );
    });
  });

  group('PocketBaseAuthProvider — session restore and sign out', () {
    test('refreshes the stored token on init', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PocketBaseAuthProvider.tokenKey: 'old-token',
        PocketBaseAuthProvider.emailKey: 'daniel@example.com',
      });
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        return _response(request, <String, dynamic>{
          'token': 'fresh-token',
          'record': <String, dynamic>{
            'id': 'rec-1',
            'email': 'daniel@example.com',
          },
        });
      });

      await auth.init();

      expect(auth.status, AuthStatus.signedIn);
      expect(auth.email, 'daniel@example.com');
      final refresh = requests.single;
      expect(refresh.url.path, endsWith('/auth-refresh'));
      expect(refresh.method, 'POST');
      expect(refresh.headers['Authorization'], 'old-token');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PocketBaseAuthProvider.tokenKey), 'fresh-token');
    });

    test('an invalid token clears the stored session', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PocketBaseAuthProvider.tokenKey: 'stale-token',
        PocketBaseAuthProvider.emailKey: 'daniel@example.com',
      });
      final auth = _provider(
        <http.Request>[],
        (request) async => _response(
          request,
          _errorBody(status: 401, message: 'Failed to authenticate.'),
          status: 401,
        ),
      );

      await auth.init();

      expect(auth.status, AuthStatus.signedOut);
      expect(auth.email, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PocketBaseAuthProvider.tokenKey), isNull);
      expect(prefs.getString(PocketBaseAuthProvider.emailKey), isNull);
    });

    test('a network failure keeps the cached session', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PocketBaseAuthProvider.tokenKey: 'valid-token',
        PocketBaseAuthProvider.emailKey: 'daniel@example.com',
      });
      final auth = _provider(
        <http.Request>[],
        (request) => throw http.ClientException('offline', request.url),
      );

      await auth.init();

      expect(auth.status, AuthStatus.signedIn);
      expect(auth.email, 'daniel@example.com');
    });

    test('without a stored token init signs out', () async {
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        return _response(request, _authBody());
      });

      await auth.init();

      expect(auth.status, AuthStatus.signedOut);
      expect(requests, isEmpty);
    });

    test('signOut clears local storage without a server call', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PocketBaseAuthProvider.tokenKey: 'valid-token',
        PocketBaseAuthProvider.emailKey: 'daniel@example.com',
      });
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        return _response(request, _authBody());
      });
      await auth.init();
      requests.clear();
      expect(auth.status, AuthStatus.signedIn);

      await auth.signOut();

      expect(auth.status, AuthStatus.signedOut);
      expect(auth.email, isNull);
      expect(requests, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PocketBaseAuthProvider.tokenKey), isNull);
      expect(prefs.getString(PocketBaseAuthProvider.emailKey), isNull);
      expect(prefs.getString(PocketBaseAuthProvider.userIdKey), isNull);
    });
  });

  group('PocketBaseAuthProvider — shared client session', () {
    test('signing in and out keeps the client session in sync', () async {
      final requests = <http.Request>[];
      final client = PocketBaseClient(
        baseUrl: _base,
        httpClient: MockClient((request) async {
          requests.add(request);
          return _response(request, _authBody());
        }),
      );
      addTearDown(client.close);
      final auth = PocketBaseAuthProvider(client: client);
      addTearDown(auth.dispose);

      final error = await auth.signInWithPassword(
        email: 'daniel@example.com',
        password: 'secret-password',
      );

      expect(error, isNull);
      // The data layer reads token + record id from the same client.
      expect(client.session?.token, 'jwt-token');
      expect(client.session?.userId, 'rec-1');
      expect(client.session?.email, 'daniel@example.com');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PocketBaseAuthProvider.userIdKey), 'rec-1');

      await auth.signOut();

      expect(client.session, isNull);
    });

    test('a restored session is applied to the client', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PocketBaseAuthProvider.tokenKey: 'old-token',
        PocketBaseAuthProvider.emailKey: 'daniel@example.com',
        PocketBaseAuthProvider.userIdKey: 'rec-1',
      });
      final client = PocketBaseClient(
        baseUrl: _base,
        httpClient: MockClient(
          (request) async => _response(request, <String, dynamic>{
            'token': 'fresh-token',
            'record': <String, dynamic>{
              'id': 'rec-1',
              'email': 'daniel@example.com',
            },
          }),
        ),
      );
      addTearDown(client.close);
      final auth = PocketBaseAuthProvider(client: client);
      addTearDown(auth.dispose);

      await auth.init();

      expect(client.session?.token, 'fresh-token');
      expect(client.session?.userId, 'rec-1');
    });
  });
}
