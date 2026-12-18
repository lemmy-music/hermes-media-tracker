/// Shared helpers for the repository tests: a [PocketBaseClient] whose HTTP
/// transport is a [MockClient] (no network) plus a signed-in session, and
/// builders for PocketBase's list/record response shapes.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:media_tracker/services/pocketbase_client.dart';

/// Base URL of the stubbed backend (never contacted).
const String kTestPocketBaseUrl = 'https://pb.example';

/// Token of the signed-in test session.
const String kTestToken = 'token-1';

/// User id of the signed-in test session.
const String kTestUserId = 'user-1';

/// Builds a [PocketBaseClient] backed by [handler] (no network) with the
/// signed-in test session applied. Every request is appended to [requests].
PocketBaseClient pocketBaseTestClient(
  List<http.Request> requests,
  Future<http.Response> Function(http.Request request) handler,
) {
  final client = PocketBaseClient(
    baseUrl: kTestPocketBaseUrl,
    httpClient: MockClient((request) async {
      requests.add(request);
      return handler(request);
    }),
  );
  client.setSession(
    const PocketBaseSession(
      token: kTestToken,
      userId: kTestUserId,
      email: 'daniel@example.com',
    ),
  );
  return client;
}

/// A JSON [http.Response] for [request].
http.Response jsonResponse(
  http.Request request,
  Object? body, {
  int status = 200,
}) => http.Response(
  jsonEncode(body),
  status,
  request: request,
  headers: <String, String>{'content-type': 'application/json'},
);

/// PocketBase list envelope for one page of [items].
///
/// `totalItems` defaults to this page's row count; tests that simulate a
/// multi-page or a **truncated** read pass the server's announced total
/// explicitly (the repository compares it with what actually arrived and
/// throws on a short read).
Map<String, dynamic> pocketBaseList(
  List<Map<String, dynamic>> items, {
  int page = 1,
  int perPage = 500,
  int? totalItems,
  int? totalPages,
}) => <String, dynamic>{
  'page': page,
  'perPage': perPage,
  'totalItems': totalItems ?? items.length,
  'totalPages': totalPages ?? 1,
  'items': items,
};

/// Whether [request] targets PocketBase's transactional batch endpoint.
bool isBatchRequest(http.Request request) => request.url.path == '/api/batch';

/// The `requests` array of a `POST /api/batch` body, in sent order.
List<Map<String, dynamic>> batchRequests(http.Request request) {
  final body = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
  return (body['requests'] as List)
      .map((entry) => Map<String, dynamic>.from(entry as Map))
      .toList();
}

/// A successful `POST /api/batch` response: a JSON **array** with one
/// `{"status": 200, "body": …}` entry per sub-request.
http.Response batchJsonResponse(
  http.Request request,
  List<Map<String, dynamic>?> bodies, {
  List<int>? statuses,
}) => http.Response(
  jsonEncode(<Map<String, dynamic>>[
    for (var i = 0; i < bodies.length; i++)
      <String, dynamic>{
        'status': statuses == null ? 200 : statuses[i],
        'body': bodies[i],
      },
  ]),
  200,
  request: request,
  headers: <String, String>{'content-type': 'application/json'},
);

/// PocketBase's 400 answer for a failed batch transaction.
http.Response batchFailureResponse(http.Request request) =>
    jsonResponse(request, <String, dynamic>{
      'status': 400,
      'message': 'Batch transaction failed.',
      'data': <String, dynamic>{
        'requests': <String, dynamic>{
          '0': <String, dynamic>{
            'code': 'batch_request_failed',
            'response': <String, dynamic>{
              'status': 400,
              'message': 'Failed to create record.',
              'data': <String, dynamic>{},
            },
          },
        },
      },
    }, status: 400);
