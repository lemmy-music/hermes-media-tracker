import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:media_tracker/models/media_item.dart';
import 'package:media_tracker/repositories/media_repository.dart';
import 'package:media_tracker/services/pocketbase_client.dart';

import 'pocketbase_test_helpers.dart';

/// A minimal PocketBase media-item record (all nullable fields "empty").
Map<String, dynamic> _movieRecord({
  String id = 'item-1',
  String title = 'Inception',
}) => <String, dynamic>{
  'id': id,
  'user_id': 'user-1',
  'kind': 'movie',
  'title': title,
  'original_title': '',
  'release_year': 2010,
  'overview': '',
  'poster_url': '',
  'external_source': 'tmdb',
  'external_id': '27205',
  'authors': <dynamic>[],
  'total_pages': 0,
  'isbn': '',
  'total_seasons': 0,
  'total_episodes': 0,
  'runtime': 148,
  'status': 'planned',
  'progress_percent': 0,
  'progress_current': 0,
  'started_at': '',
  'completed_at': '',
  'created_at': '2026-01-01 00:00:00.000Z',
  'updated_at': '2026-01-01 00:00:00.000Z',
};

void main() {
  group('MediaRepository.fetchAll', () {
    test('walks every page and normalizes PocketBase records', () async {
      final requests = <http.Request>[];
      final client = pocketBaseTestClient(requests, (request) async {
        final page = int.parse(request.url.queryParameters['page']!);
        if (page == 1) {
          return jsonResponse(
            request,
            pocketBaseList(
              <Map<String, dynamic>>[_movieRecord(id: 'item-2')],
              page: 1,
              totalItems: 2,
              totalPages: 2,
            ),
          );
        }
        return jsonResponse(
          request,
          pocketBaseList(
            <Map<String, dynamic>>[
              <String, dynamic>{
                ..._movieRecord(id: 'item-1', title: 'Dune'),
                'kind': 'book',
                'release_year': 0,
                'runtime': 0,
                'total_pages': 412,
                'authors': <dynamic>['Frank Herbert'],
                'status': 'completed',
                'progress_percent': 100,
              },
            ],
            page: 2,
            totalItems: 2,
            totalPages: 2,
          ),
        );
      });

      final items = await MediaRepository(client).fetchAll();

      expect(requests, hasLength(2));
      expect(requests.first.method, 'GET');
      expect(
        requests.first.url.path,
        '/api/collections/iwatched_media_items/records',
      );
      expect(requests.first.url.queryParameters['perPage'], '500');
      expect(requests.first.url.queryParameters['sort'], '-created_at');
      expect(requests.first.url.queryParameters['page'], '1');
      expect(requests.first.headers['Authorization'], kTestToken);
      expect(requests.last.url.queryParameters['page'], '2');

      expect(items.map((item) => item.id), <String>['item-2', 'item-1']);
      final movie = items.first;
      expect(movie.title, 'Inception');
      expect(movie.overview, isNull);
      expect(movie.posterUrl, isNull);
      expect(movie.originalTitle, isNull);
      expect(movie.isbn, isNull);
      expect(movie.totalPages, isNull);
      expect(movie.totalSeasons, isNull);
      expect(movie.progressPercent, isNull);
      expect(movie.progressCurrent, isNull);
      expect(movie.startedAt, isNull);
      expect(movie.completedAt, isNull);
      expect(movie.authors, isEmpty);
      expect(movie.releaseYear, 2010);
      expect(movie.runtime, 148);

      final book = items.last;
      expect(book.kind, MediaKind.book);
      expect(book.releaseYear, isNull);
      expect(book.runtime, isNull);
      expect(book.totalPages, 412);
      expect(book.authors, <String>['Frank Herbert']);
      expect(book.progressPercent, 100);
    });

    test('fails loudly when fewer records arrive than announced', () async {
      final requests = <http.Request>[];
      final client = pocketBaseTestClient(
        requests,
        (request) async => jsonResponse(
          request,
          pocketBaseList(<Map<String, dynamic>>[_movieRecord()], totalItems: 3),
        ),
      );

      await expectLater(
        MediaRepository(client).fetchAll(),
        throwsA(
          isA<MediaRepositoryException>()
              .having(
                (error) => error.message,
                'message',
                contains('Incomplete read: expected 3 records, got 1.'),
              )
              .having(
                (error) => error.cause,
                'cause',
                isA<PocketBaseException>(),
              ),
        ),
      );
      expect(requests, hasLength(1));
    });

    test('a page loop that stops short also fails loudly', () async {
      // The server announces two pages of two records, but the second page
      // comes back empty — the shape a capped perPage produces.
      final requests = <http.Request>[];
      final client = pocketBaseTestClient(requests, (request) async {
        final page = int.parse(request.url.queryParameters['page']!);
        return jsonResponse(
          request,
          pocketBaseList(
            page == 1
                ? <Map<String, dynamic>>[_movieRecord()]
                : const <Map<String, dynamic>>[],
            page: page,
            totalItems: 2,
            totalPages: 2,
          ),
        );
      });

      await expectLater(
        MediaRepository(client).fetchAllEpisodes(),
        throwsA(
          isA<MediaRepositoryException>().having(
            (error) => error.message,
            'message',
            contains('Incomplete read: expected 2 records, got 1.'),
          ),
        ),
      );
      expect(requests, hasLength(2));
    });
  });

  group('MediaRepository.fetchById', () {
    test('returns null when PocketBase answers 404', () async {
      final requests = <http.Request>[];
      final client = pocketBaseTestClient(
        requests,
        (request) async => jsonResponse(request, <String, dynamic>{
          'status': 404,
          'message': "The requested resource wasn't found.",
          'data': <String, dynamic>{},
        }, status: 404),
      );

      final item = await MediaRepository(client).fetchById('gone');

      expect(item, isNull);
      expect(
        requests.single.url.path,
        '/api/collections/iwatched_media_items/records/gone',
      );
    });

    test('returns the normalized record otherwise', () async {
      final client = pocketBaseTestClient(
        <http.Request>[],
        (request) async => jsonResponse(request, _movieRecord()),
      );

      final item = await MediaRepository(client).fetchById('item-1');

      expect(item, isNotNull);
      expect(item!.id, 'item-1');
      expect(item.title, 'Inception');
      expect(item.overview, isNull);
    });
  });

  group('MediaRepository.findByExternal', () {
    test('filters on both external ids and survives a quote', () async {
      final requests = <http.Request>[];
      final client = pocketBaseTestClient(
        requests,
        (request) async => jsonResponse(
          request,
          pocketBaseList(<Map<String, dynamic>>[_movieRecord()]),
        ),
      );

      final item = await MediaRepository(
        client,
      ).findByExternal('tmdb', "27'205");

      final query = requests.single.url.queryParameters;
      expect(query['perPage'], '1');
      expect(
        query['filter'],
        "(external_source='tmdb' && external_id='27\\'205')",
      );
      expect(item, isNotNull);
      expect(item!.id, 'item-1');
    });

    test('returns null when nothing matches', () async {
      final client = pocketBaseTestClient(
        <http.Request>[],
        (request) async => jsonResponse(
          request,
          pocketBaseList(const <Map<String, dynamic>>[]),
        ),
      );

      expect(await MediaRepository(client).findByExternal('tmdb', '1'), isNull);
    });
  });

  group('MediaRepository.insert', () {
    test('posts a new record with user_id and no server fields', () async {
      final requests = <http.Request>[];
      final client = pocketBaseTestClient(requests, (request) async {
        final body = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
        return jsonResponse(request, <String, dynamic>{
          ...body,
          'id': 'new-id',
          'created_at': '2026-01-01 00:00:00.000Z',
          'updated_at': '2026-01-01 00:00:00.000Z',
        });
      });

      final stored = await MediaRepository(client).insert(
        const MediaItem(
          id: 'local-id',
          kind: MediaKind.movie,
          title: 'Inception',
          releaseYear: 2010,
        ),
      );

      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '/api/collections/iwatched_media_items/records');
      final body = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
      expect(body['user_id'], kTestUserId);
      expect(body['kind'], 'movie');
      expect(body['title'], 'Inception');
      expect(body['release_year'], 2010);
      expect(body['status'], 'planned');
      // The server assigns id / created_at / updated_at itself.
      expect(body.containsKey('id'), isFalse);
      expect(body.containsKey('created_at'), isFalse);
      expect(body.containsKey('updated_at'), isFalse);
      expect(stored.id, 'new-id');
      expect(stored.title, 'Inception');
    });
  });

  group('MediaRepository.delete', () {
    test('deletes only the item — PocketBase cascades the children', () async {
      final requests = <http.Request>[];
      final client = pocketBaseTestClient(requests, (request) async {
        return http.Response('', 204, request: request);
      });

      await MediaRepository(client).delete('item-1');

      // Server-side cascade: no child lookups, no child deletes, no batch.
      expect(requests, hasLength(1));
      expect(requests.single.method, 'DELETE');
      expect(
        requests.single.url.path,
        '/api/collections/iwatched_media_items/records/item-1',
      );
      expect(requests.single.headers['Authorization'], kTestToken);
      final deletes = requests
          .where((request) => request.method == 'DELETE')
          .map((request) => request.url.path)
          .toList();
      expect(deletes, <String>[
        '/api/collections/iwatched_media_items/records/item-1',
      ]);
    });

    test('deleteAll removes every item of the library in one batch', () async {
      final requests = <http.Request>[];
      final client = pocketBaseTestClient(requests, (request) async {
        if (request.method == 'GET' &&
            request.url.path.contains('iwatched_media_items')) {
          return jsonResponse(
            request,
            pocketBaseList(<Map<String, dynamic>>[
              _movieRecord(id: 'item-1'),
              _movieRecord(id: 'item-2'),
            ]),
          );
        }
        if (isBatchRequest(request)) {
          return batchJsonResponse(
            request,
            List<Map<String, dynamic>?>.filled(
              batchRequests(request).length,
              null,
            ),
            statuses: List<int>.filled(batchRequests(request).length, 204),
          );
        }
        return http.Response('', 204, request: request);
      });

      await MediaRepository(client).deleteAll();

      // One unfiltered list, then ONE batch with both deletes.
      expect(requests, hasLength(2));
      expect(requests.first.method, 'GET');
      expect(requests.first.url.queryParameters.containsKey('filter'), isFalse);
      final batch = requests.last;
      expect(isBatchRequest(batch), isTrue);
      expect(batch.method, 'POST');
      expect(batch.headers['Authorization'], kTestToken);
      expect(batchRequests(batch), <Map<String, dynamic>>[
        <String, dynamic>{
          'method': 'DELETE',
          'url': '/api/collections/iwatched_media_items/records/item-1',
        },
        <String, dynamic>{
          'method': 'DELETE',
          'url': '/api/collections/iwatched_media_items/records/item-2',
        },
      ]);
      // No single DELETE outside the batch.
      expect(requests.where((r) => r.method == 'DELETE'), isEmpty);
    });

    test(
      'deleteAll falls back to single deletes when /api/batch is missing',
      () async {
        final requests = <http.Request>[];
        final client = pocketBaseTestClient(requests, (request) async {
          if (request.method == 'GET') {
            return jsonResponse(
              request,
              pocketBaseList(<Map<String, dynamic>>[
                _movieRecord(id: 'item-1'),
                _movieRecord(id: 'item-2'),
              ]),
            );
          }
          if (isBatchRequest(request)) {
            return jsonResponse(request, <String, dynamic>{
              'status': 404,
              'message': "The requested resource wasn't found.",
              'data': <String, dynamic>{},
            }, status: 404);
          }
          return http.Response('', 204, request: request);
        });

        await MediaRepository(client).deleteAll();

        final deletes = requests
            .where((request) => request.method == 'DELETE')
            .map((request) => request.url.path)
            .toList();
        expect(deletes, <String>[
          '/api/collections/iwatched_media_items/records/item-1',
          '/api/collections/iwatched_media_items/records/item-2',
        ]);
      },
    );
  });

  group('MediaRepository errors', () {
    test('maps a PocketBase 401 to a sign-in message', () async {
      final client = pocketBaseTestClient(
        <http.Request>[],
        (request) async => jsonResponse(request, <String, dynamic>{
          'status': 401,
          'message': 'Failed to authenticate.',
          'data': <String, dynamic>{},
        }, status: 401),
      );

      await expectLater(
        MediaRepository(client).fetchAll(),
        throwsA(
          isA<MediaRepositoryException>().having(
            (error) => error.message,
            'message',
            contains('signing in again'),
          ),
        ),
      );
    });

    test('a transport failure uses the fallback message', () async {
      final client = pocketBaseTestClient(
        <http.Request>[],
        (request) => throw http.ClientException('offline', request.url),
      );

      await expectLater(
        MediaRepository(client).fetchAll(),
        throwsA(
          isA<MediaRepositoryException>().having(
            (error) => error.message,
            'message',
            'Could not load your library.',
          ),
        ),
      );
    });

    test('a write without a session refuses with not-signed-in', () {
      final client = PocketBaseClient(
        baseUrl: kTestPocketBaseUrl,
        httpClient: MockClient(
          (request) async => jsonResponse(request, <String, dynamic>{}),
        ),
      );
      addTearDown(client.close);

      expect(
        () => MediaRepository(
          client,
        ).insert(const MediaItem(kind: MediaKind.movie, title: 'x')),
        throwsA(
          isA<MediaRepositoryException>().having(
            (error) => error.message,
            'message',
            'You are not signed in.',
          ),
        ),
      );
    });
  });
}
