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
  'record': <String, dynamic>{'id': 'rec-1', 'email': email, 'verified': true},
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

Map<String, dynamic> _validationNotUnique() => <String, dynamic>{
  'status': 400,
  'message': 'Failed to create record.',
  'data': <String, dynamic>{
    'email': <String, dynamic>{
      'code': 'validation_not_unique',
      'message': 'The email is invalid or already in use.',
    },
  },
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('describeAuthError', () {
    test('explains rate limiting', () {
      const error = PocketBaseException(429, 'Too many requests.');

      expect(describeAuthError(error), contains('Too many requests'));
      expect(describeAuthError(error, strings: _de), _de.authRateLimited);

      const attempts = PocketBaseException(
        429,
        'Too many attempts, please try again later with a new OTP.',
      );
      expect(
        describeAuthError(attempts, strings: _de, forCode: true),
        _de.authRateLimited,
      );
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

    test('localizes a wrong or expired code', () {
      const failure = PocketBaseException(400, 'Invalid or expired OTP.');

      expect(
        describeAuthError(failure, strings: _de, forCode: true),
        _de.authCodeInvalid,
      );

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
    test('creates the account first and redeems the code', () async {
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        if (request.url.path.endsWith('/records')) {
          return _response(request, <String, dynamic>{
            'id': 'rec-1',
            'email': 'daniel@example.com',
            'verified': false,
          });
        }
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

      // Create comes first, then request-otp, then auth-with-otp.
      expect(requests, hasLength(3));
      final create = requests[0];
      final otpRequest = requests[1];
      final otpVerify = requests[2];

      expect(create.method, 'POST');
      expect(
        create.url.toString(),
        'https://pb.example/api/collections/iwatched_users/records',
      );
      final createBody = jsonDecode(create.body) as Map<String, dynamic>;
      expect(createBody['email'], 'daniel@example.com');
      expect(createBody['emailVisibility'], isFalse);
      // A random, never shown 32-char password is required by PocketBase even
      // though password login is disabled.
      final password = createBody['password'] as String;
      expect(password, matches(RegExp(r'^[A-Za-z0-9]{32}$')));
      expect(password.length, greaterThanOrEqualTo(8));
      expect(createBody['passwordConfirm'], password);

      expect(otpRequest.method, 'POST');
      expect(
        otpRequest.url.toString(),
        'https://pb.example/api/collections/iwatched_users/request-otp',
      );
      expect(jsonDecode(otpRequest.body), <String, dynamic>{
        'email': 'daniel@example.com',
      });

      expect(otpVerify.method, 'POST');
      expect(
        otpVerify.url.toString(),
        'https://pb.example/api/collections/iwatched_users/auth-with-otp',
      );
      expect(jsonDecode(otpVerify.body), <String, dynamic>{
        'otpId': 'otp-42',
        'password': '123456',
      });

      // The session is persisted for the next start.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PocketBaseAuthProvider.tokenKey), 'jwt-token');
      expect(
        prefs.getString(PocketBaseAuthProvider.emailKey),
        'daniel@example.com',
      );
    });

    test('uses a fresh random password for every create attempt', () async {
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        if (request.url.path.endsWith('/records')) {
          return _response(request, <String, dynamic>{
            'id': 'rec-1',
            'email': 'daniel@example.com',
          });
        }
        return _response(request, <String, dynamic>{'otpId': 'otp-1'});
      });

      await auth.requestEmailCode('daniel@example.com');
      await auth.requestEmailCode('daniel@example.com');

      final passwords = requests
          .where((r) => r.url.path.endsWith('/records'))
          .map((r) => (jsonDecode(r.body) as Map<String, dynamic>)['password'])
          .cast<String>()
          .toList();
      expect(passwords, hasLength(2));
      expect(passwords[0], isNot(passwords[1]));
      for (final password in passwords) {
        expect(password.length, 32);
      }
    });

    test(
      'tolerates an already existing account (validation_not_unique)',
      () async {
        final requests = <http.Request>[];
        final auth = _provider(requests, (request) async {
          if (request.url.path.endsWith('/records')) {
            return _response(request, _validationNotUnique(), status: 400);
          }
          if (request.url.path.endsWith('/request-otp')) {
            return _response(request, <String, dynamic>{'otpId': 'otp-7'});
          }
          return _response(request, _authBody());
        });

        final requestError = await auth.requestEmailCode('daniel@example.com');

        expect(requestError, isNull);
        expect(requests, hasLength(2));
        expect(requests[0].url.path, endsWith('/records'));
        expect(requests[1].url.path, endsWith('/request-otp'));

        final verifyError = await auth.verifyEmailCode(
          email: 'daniel@example.com',
          code: '123456',
        );
        expect(verifyError, isNull);
        expect(auth.status, AuthStatus.signedIn);
      },
    );

    test(
      'tolerates a rate-limited create (429) and still requests the code',
      () async {
        final requests = <http.Request>[];
        final auth = _provider(requests, (request) async {
          if (request.url.path.endsWith('/records')) {
            return _response(
              request,
              _errorBody(status: 429, message: 'Too many requests.'),
              status: 429,
            );
          }
          if (request.url.path.endsWith('/request-otp')) {
            return _response(request, <String, dynamic>{'otpId': 'otp-9'});
          }
          return _response(request, _authBody());
        });

        final requestError = await auth.requestEmailCode('daniel@example.com');

        expect(requestError, isNull);
        expect(requests, hasLength(2));
        expect(requests[0].url.path, endsWith('/records'));
        expect(requests[1].url.path, endsWith('/request-otp'));

        final verifyError = await auth.verifyEmailCode(
          email: 'daniel@example.com',
          code: '123456',
        );
        expect(verifyError, isNull);
        expect(auth.status, AuthStatus.signedIn);
      },
    );

    test('reports a rate limit when requesting the code fails', () async {
      final requests = <http.Request>[];
      final auth = _provider(requests, (request) async {
        if (request.url.path.endsWith('/records')) {
          return _response(request, <String, dynamic>{
            'id': 'rec-1',
            'email': 'daniel@example.com',
          });
        }
        return _response(
          request,
          _errorBody(status: 429, message: 'Too many requests.'),
          status: 429,
        );
      }, language: AppLanguage.de);

      final error = await auth.requestEmailCode('daniel@example.com');

      expect(error, _de.authRateLimited);
      expect(requests, hasLength(2));
      expect(requests[1].url.path, endsWith('/request-otp'));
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

    test('a wrong or expired code returns the localized code error', () async {
      final auth = _provider(<http.Request>[], (request) async {
        if (request.url.path.endsWith('/records')) {
          return _response(request, <String, dynamic>{
            'id': 'rec-1',
            'email': 'daniel@example.com',
          });
        }
        if (request.url.path.endsWith('/request-otp')) {
          return _response(request, <String, dynamic>{'otpId': 'otp-1'});
        }
        return _response(
          request,
          _errorBody(status: 400, message: 'Invalid or expired OTP.'),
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

    test(
      'too many wrong codes returns the localized rate-limit error',
      () async {
        final auth = _provider(<http.Request>[], (request) async {
          if (request.url.path.endsWith('/records')) {
            return _response(request, <String, dynamic>{
              'id': 'rec-1',
              'email': 'daniel@example.com',
            });
          }
          if (request.url.path.endsWith('/request-otp')) {
            return _response(request, <String, dynamic>{'otpId': 'otp-1'});
          }
          return _response(
            request,
            _errorBody(
              status: 429,
              message:
                  'Too many attempts, please try again later with a new '
                  'OTP.',
            ),
            status: 429,
          );
        }, language: AppLanguage.de);

        await auth.requestEmailCode('daniel@example.com');
        final error = await auth.verifyEmailCode(
          email: 'daniel@example.com',
          code: '000000',
        );

        expect(error, _de.authRateLimited);
        expect(auth.status, isNot(AuthStatus.signedIn));
      },
    );

    test('catches a network failure when requesting a code', () async {
      final auth = _provider(
        <http.Request>[],
        (request) => throw http.ClientException('offline', request.url),
        language: AppLanguage.de,
      );

      final error = await auth.requestEmailCode('daniel@example.com');

      expect(error, _de.authNetworkError);
    });

    test('catches a network failure when verifying the code', () async {
      final auth = _provider(<http.Request>[], (request) async {
        if (request.url.path.endsWith('/records')) {
          return _response(request, <String, dynamic>{
            'id': 'rec-1',
            'email': 'daniel@example.com',
          });
        }
        if (request.url.path.endsWith('/request-otp')) {
          return _response(request, <String, dynamic>{'otpId': 'otp-1'});
        }
        throw http.ClientException('offline', request.url);
      }, language: AppLanguage.de);

      await auth.requestEmailCode('daniel@example.com');
      final error = await auth.verifyEmailCode(
        email: 'daniel@example.com',
        code: '123456',
      );

      expect(error, _de.authNetworkError);
      expect(auth.status, isNot(AuthStatus.signedIn));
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
          if (request.url.path.endsWith('/records')) {
            return _response(request, <String, dynamic>{
              'id': 'rec-1',
              'email': 'daniel@example.com',
            });
          }
          if (request.url.path.endsWith('/request-otp')) {
            return _response(request, <String, dynamic>{'otpId': 'otp-1'});
          }
          return _response(request, _authBody());
        }),
      );
      addTearDown(client.close);
      final auth = PocketBaseAuthProvider(client: client);
      addTearDown(auth.dispose);

      final requestError = await auth.requestEmailCode('daniel@example.com');
      expect(requestError, isNull);
      final verifyError = await auth.verifyEmailCode(
        email: 'daniel@example.com',
        code: '123456',
      );
      expect(verifyError, isNull);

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
