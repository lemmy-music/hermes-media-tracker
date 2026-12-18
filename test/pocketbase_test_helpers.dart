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
