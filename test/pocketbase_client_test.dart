import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:media_tracker/config/app_config.dart';
import 'package:media_tracker/services/pocketbase_client.dart';

http.Response _json(
  http.Request request,
  Map<String, dynamic> body, {
  int status = 200,
}) => http.Response(
  jsonEncode(body),
  status,
  request: request,
  headers: <String, String>{'content-type': 'application/json'},
);

PocketBaseClient _client(
  List<http.Request> requests,
  Future<http.Response> Function(http.Request request) handler, {
  String baseUrl = 'https://pb.example',
}) {
  final client = PocketBaseClient(
    baseUrl: baseUrl,
    httpClient: MockClient((request) async {
      requests.add(request);
      return handler(request);
    }),
  );
  addTearDown(client.close);
  return client;
}

void main() {
  test('defaults to the PocketBase production URL', () {
    expect(AppConfig.pocketbaseUrl, 'https://backend.lemmy.homes');
  });

  test('normalizes a trailing slash and builds API URLs', () {
    final requests = <http.Request>[];
    final client = _client(
      requests,
      (request) async => _json(request, <String, dynamic>{}),
      baseUrl: 'https://pb.example/',
    );

    expect(client.baseUrl, 'https://pb.example');
    expect(
      client.apiUri('collections/iwatched_users/records').toString(),
      'https://pb.example/api/collections/iwatched_users/records',
    );
    expect(
      client.apiUri('collections/x/records', {'page': '2'}).toString(),
      'https://pb.example/api/collections/x/records?page=2',
    );
  });

  group('auth endpoints', () {
    test('requestOtp posts the email and returns the otpId', () async {
      final requests = <http.Request>[];
      final client = _client(
        requests,
        (request) async =>
            _json(request, <String, dynamic>{'otpId': 'otp-123'}),
      );

      final otpId = await client.requestOtp('daniel@example.com');

      expect(otpId, 'otp-123');
      final request = requests.single;
      expect(request.method, 'POST');
      expect(
        request.url.toString(),
        'https://pb.example/api/collections/iwatched_users/request-otp',
      );
      expect(jsonDecode(request.body), {'email': 'daniel@example.com'});
    });

    test('requestOtp rejects a response without an otpId', () async {
      final client = _client(
        <http.Request>[],
        (request) async => _json(request, <String, dynamic>{}),
      );

      await expectLater(
        client.requestOtp('daniel@example.com'),
        throwsA(
          isA<PocketBaseException>().having(
            (e) => e.statusCode,
            'statusCode',
            0,
          ),
        ),
      );
    });

    test('authWithOtp posts otpId + password and parses the session', () async {
      final requests = <http.Request>[];
      final client = _client(
        requests,
        (request) async => _json(request, <String, dynamic>{
          'token': 'jwt-abc',
          'record': <String, dynamic>{
            'id': 'rec-9',
            'email': 'daniel@example.com',
            'verified': false,
          },
        }),
      );

      final session = await client.authWithOtp(
        otpId: 'otp-123',
        code: '123456',
      );

      expect(session.token, 'jwt-abc');
      expect(session.userId, 'rec-9');
      expect(session.email, 'daniel@example.com');
      final request = requests.single;
      expect(request.url.path, endsWith('/auth-with-otp'));
      // PocketBase expects the code in `password` — NOT `otp` (sending `otp`
      // fails with validation_required for `password`).
      expect(jsonDecode(request.body), {
        'otpId': 'otp-123',
        'password': '123456',
      });
    });

    test('authWithPassword uses identity + password', () async {
      final requests = <http.Request>[];
      final client = _client(
        requests,
        (request) async => _json(request, <String, dynamic>{
          'token': 'jwt-pw',
          'record': <String, dynamic>{
            'id': 'rec-1',
            'email': 'daniel@example.com',
          },
        }),
      );

      final session = await client.authWithPassword(
        email: 'daniel@example.com',
        password: 'secret-password',
      );

      expect(session.token, 'jwt-pw');
      final request = requests.single;
      expect(request.url.path, endsWith('/auth-with-password'));
      expect(jsonDecode(request.body), {
        'identity': 'daniel@example.com',
        'password': 'secret-password',
      });
    });

    test('register posts the public registration payload', () async {
      final requests = <http.Request>[];
      final client = _client(
        requests,
        (request) async => _json(request, <String, dynamic>{
          'id': 'rec-2',
          'email': 'new@example.com',
          'verified': false,
        }),
      );

      final record = await client.register(
        email: 'new@example.com',
        password: 'secret-password',
      );

      expect(record['id'], 'rec-2');
      final request = requests.single;
      expect(request.method, 'POST');
      expect(
        request.url.toString(),
        'https://pb.example/api/collections/iwatched_users/records',
      );
      expect(jsonDecode(request.body), {
        'email': 'new@example.com',
        'password': 'secret-password',
        'passwordConfirm': 'secret-password',
        'emailVisibility': false,
      });
    });

    test('refresh sends the token in the Authorization header', () async {
      final requests = <http.Request>[];
      final client = _client(
        requests,
        (request) async => _json(request, <String, dynamic>{
          'token': 'fresh-jwt',
          'record': <String, dynamic>{
            'id': 'rec-1',
            'email': 'daniel@example.com',
          },
        }),
      );

      final session = await client.refresh('old-jwt');

      expect(session.token, 'fresh-jwt');
      expect(session.email, 'daniel@example.com');
      final request = requests.single;
      expect(request.url.path, endsWith('/auth-refresh'));
      expect(request.headers['Authorization'], 'old-jwt');
    });

    test('refresh maps a 401 to an unauthorized exception', () async {
      final client = _client(
        <http.Request>[],
        (request) async => _json(request, <String, dynamic>{
          'status': 401,
          'message': 'Failed to authenticate.',
          'data': <String, dynamic>{},
        }, status: 401),
      );

      await expectLater(
        client.refresh('stale-jwt'),
        throwsA(
          isA<PocketBaseException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.isUnauthorized, 'isUnauthorized', isTrue),
        ),
      );
    });
  });

  group('error handling', () {
    test('parses the PocketBase validation error format', () async {
      final client = _client(
        <http.Request>[],
        (request) async => _json(request, <String, dynamic>{
          'status': 400,
          'message': 'Failed to create record.',
          'data': <String, dynamic>{
            'email': <String, dynamic>{
              'code': 'validation_not_unique',
              'message': 'The email is invalid or already in use.',
            },
            'password': <String, dynamic>{
              'code': 'validation_length',
              'message': 'Must be at least 8 characters.',
            },
          },
        }, status: 400),
      );

      await expectLater(
        client.register(email: 'x@y.de', password: 'short'),
        throwsA(
          isA<PocketBaseException>()
              .having((e) => e.statusCode, 'statusCode', 400)
              .having((e) => e.message, 'message', 'Failed to create record.')
              .having(
                (e) => e.validationCodeFor('email'),
                'email code',
                'validation_not_unique',
              )
              .having(
                (e) => e.validationCodeFor('password'),
                'password code',
                'validation_length',
              ),
        ),
      );
    });

    test('keeps a 429 status and message', () async {
      final client = _client(
        <http.Request>[],
        (request) async => _json(request, <String, dynamic>{
          'status': 429,
          'message': 'Too many requests.',
        }, status: 429),
      );

      await expectLater(
        client.requestOtp('daniel@example.com'),
        throwsA(
          isA<PocketBaseException>()
              .having((e) => e.statusCode, 'statusCode', 429)
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue),
        ),
      );
    });

    test('tolerates a non-JSON error body', () async {
      final client = _client(
        <http.Request>[],
        (request) async => http.Response('<html>bad gateway</html>', 502),
      );

      await expectLater(
        client.requestOtp('daniel@example.com'),
        throwsA(
          isA<PocketBaseException>()
              .having((e) => e.statusCode, 'statusCode', 502)
              .having((e) => e.message, 'message', 'HTTP 502'),
        ),
      );
    });

    test('lets a transport failure propagate', () async {
      final client = _client(
        <http.Request>[],
        (request) => throw http.ClientException('offline', request.url),
      );

      await expectLater(
        client.requestOtp('daniel@example.com'),
        throwsA(isA<http.ClientException>()),
      );
    });
  });

  group('session', () {
    test('an auth request attaches the session token', () async {
      final requests = <http.Request>[];
      final client = _client(
        requests,
        (request) async =>
            _json(request, <String, dynamic>{'items': <dynamic>[]}),
      );
      client.setSession(
        const PocketBaseSession(token: 'jwt-1', userId: 'rec-1'),
      );

      await client.send(
        'GET',
        'collections/iwatched_media_items/records',
        auth: true,
      );

      expect(client.session?.token, 'jwt-1');
      expect(client.token, 'jwt-1');
      expect(client.userId, 'rec-1');
      expect(requests.single.headers['Authorization'], 'jwt-1');
    });

    test('an auth request without a session fails with a 401', () async {
      final requests = <http.Request>[];
      final client = _client(
        requests,
        (request) async => _json(request, <String, dynamic>{}),
      );

      await expectLater(
        client.send(
          'GET',
          'collections/iwatched_media_items/records',
          auth: true,
        ),
        throwsA(
          isA<PocketBaseException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.isUnauthorized, 'isUnauthorized', isTrue),
        ),
      );
      expect(requests, isEmpty);
    });

    test('a plain request never sends a token', () async {
      final requests = <http.Request>[];
      final client = _client(
        requests,
        (request) async => _json(request, <String, dynamic>{'otpId': 'otp-1'}),
      );
      client.setSession(
        const PocketBaseSession(token: 'jwt-1', userId: 'rec-1'),
      );

      await client.requestOtp('daniel@example.com');

      expect(requests.single.headers.containsKey('Authorization'), isFalse);
    });

    test('setSession(null) signs the client out', () {
      final client = _client(
        <http.Request>[],
        (request) async => _json(request, <String, dynamic>{}),
      );
      client.setSession(
        const PocketBaseSession(token: 'jwt-1', userId: 'rec-1'),
      );

      client.setSession(null);

      expect(client.session, isNull);
      expect(client.token, isNull);
      expect(client.userId, isNull);
    });
  });

  group('batch / array responses', () {
    test('sendRaw returns a JSON array as-is', () async {
      final client = _client(
        <http.Request>[],
        (request) async => http.Response(
          jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{
              'status': 200,
              'body': <String, dynamic>{'id': 'ep-1'},
            },
          ]),
          200,
          request: request,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );

      final raw = await client.sendRaw('POST', 'batch');

      expect(raw, isA<List<dynamic>>());
      expect((raw as List).single, containsPair('status', 200));
    });

    test('send keeps its Map contract for a non-object payload', () async {
      final client = _client(
        <http.Request>[],
        (request) async => http.Response(
          jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{'status': 200},
          ]),
          200,
          request: request,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );

      expect(await client.send('POST', 'batch'), isEmpty);
    });

    test('sendBatch posts to /api/batch with the session token', () async {
      final requests = <http.Request>[];
      final client = _client(requests, (request) async {
        return http.Response(
          jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{
              'status': 200,
              'body': <String, dynamic>{'id': 'ep-1'},
            },
            <String, dynamic>{'status': 204, 'body': null},
          ]),
          200,
          request: request,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      client.setSession(
        const PocketBaseSession(token: 'jwt-1', userId: 'rec-1'),
      );

      final results = await client.sendBatch(<Map<String, dynamic>>[
        <String, dynamic>{
          'method': 'POST',
          'url': '/api/collections/iwatched_episodes/records',
          'body': <String, dynamic>{'name': 'Pilot'},
        },
        <String, dynamic>{
          'method': 'DELETE',
          'url': '/api/collections/iwatched_episodes/records/ep-1',
        },
      ]);

      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.toString(), 'https://pb.example/api/batch');
      expect(request.headers['Authorization'], 'jwt-1');
      expect(jsonDecode(request.body), <String, dynamic>{
        'requests': <Map<String, dynamic>>[
          <String, dynamic>{
            'method': 'POST',
            'url': '/api/collections/iwatched_episodes/records',
            'body': <String, dynamic>{'name': 'Pilot'},
          },
          <String, dynamic>{
            'method': 'DELETE',
            'url': '/api/collections/iwatched_episodes/records/ep-1',
          },
        ],
      });
      expect(results, hasLength(2));
      expect((results.first['body'] as Map)['id'], 'ep-1');
      expect(results.last['status'], 204);
    });

    test('sendBatch requires a session and an array response', () async {
      final unauthenticated = _client(
        <http.Request>[],
        (request) async => _json(request, <String, dynamic>{}),
      );
      await expectLater(
        unauthenticated.sendBatch(<Map<String, dynamic>>[]),
        throwsA(
          isA<PocketBaseException>().having(
            (e) => e.statusCode,
            'statusCode',
            401,
          ),
        ),
      );

      final objectClient = _client(
        <http.Request>[],
        (request) async => _json(request, <String, dynamic>{'ok': true}),
      );
      objectClient.setSession(
        const PocketBaseSession(token: 'jwt-1', userId: 'rec-1'),
      );
      await expectLater(
        objectClient.sendBatch(<Map<String, dynamic>>[]),
        throwsA(
          isA<PocketBaseException>().having(
            (e) => e.message,
            'message',
            contains('unexpected batch response'),
          ),
        ),
      );
    });

    test('a failed batch keeps the requests detail in data', () async {
      final client = _client(
        <http.Request>[],
        (request) async => _json(request, <String, dynamic>{
          'status': 400,
          'message': 'Batch transaction failed.',
          'data': <String, dynamic>{
            'requests': <String, dynamic>{
              '0': <String, dynamic>{
                'code': 'batch_request_failed',
                'response': <String, dynamic>{'status': 400},
              },
            },
          },
        }, status: 400),
      );
      client.setSession(
        const PocketBaseSession(token: 'jwt-1', userId: 'rec-1'),
      );

      await expectLater(
        client.sendBatch(<Map<String, dynamic>>[
          <String, dynamic>{
            'method': 'POST',
            'url': '/api/collections/iwatched_episodes/records',
            'body': <String, dynamic>{},
          },
        ]),
        throwsA(
          isA<PocketBaseException>()
              .having((e) => e.statusCode, 'statusCode', 400)
              .having((e) => e.message, 'message', 'Batch transaction failed.')
              .having(
                (e) => (e.data['requests'] as Map)['0'],
                'data.requests.0',
                containsPair('code', 'batch_request_failed'),
              ),
        ),
      );
    });
  });
}
