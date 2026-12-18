import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:media_tracker/l10n/app_language.dart';
import 'package:media_tracker/l10n/app_strings.dart';
import 'package:media_tracker/models/episode.dart';
import 'package:media_tracker/repositories/media_repository.dart';
import 'package:media_tracker/services/pocketbase_client.dart';
import 'package:media_tracker/services/unload_guard.dart';

import 'pocketbase_test_helpers.dart';

/// A stored episode row as PocketBase returns it.
Map<String, dynamic> _storedRow(
  String mediaItemId,
  int season,
  int episode, {
  String? id,
  bool watched = false,
}) => <String, dynamic>{
  'id': id ?? 'old-$mediaItemId-$season-$episode',
  'user_id': kTestUserId,
  'media_item_id': mediaItemId,
  'season_number': season,
  'episode_number': episode,
  'name': 'E$episode',
  'overview': '',
  'air_date': '',
  'still_url': '',
  'runtime': 0,
  'watched': watched,
  'watched_at': '',
  'created_at': '2026-01-01 00:00:00.000Z',
};

/// Incoming episodes `1..count` of one season/media item.
List<Episode> _episodes(String mediaItemId, {int season = 1, int count = 1}) =>
    <Episode>[
      for (var n = 1; n <= count; n++)
        Episode(
          mediaItemId: mediaItemId,
          seasonNumber: season,
          episodeNumber: n,
          name: 'E$n',
          watched: n.isEven,
          watchedAt: n.isEven ? DateTime.utc(2026, 1, 1) : null,
        ),
    ];

/// Client whose transport answers `GET` with [existing] and `POST /api/batch`
/// by echoing one stored row per sub-request (POST → new id, PATCH → the id
/// from the url, DELETE → empty body). [onBatch] can override the batch
/// response to exercise failures.
PocketBaseClient _client(
  List<http.Request> requests, {
  List<Map<String, dynamic>> existing = const <Map<String, dynamic>>[],
  http.Response Function(http.Request request)? onBatch,
}) {
  return pocketBaseTestClient(requests, (request) async {
    if (isBatchRequest(request)) {
      if (onBatch != null) return onBatch(request);
      final bodies = <Map<String, dynamic>?>[];
      for (final sub in batchRequests(request)) {
        final method = sub['method'] as String;
        final url = sub['url'] as String;
        final body = Map<String, dynamic>.from(
          (sub['body'] as Map?) ?? const <String, dynamic>{},
        );
        if (method == 'POST') {
          bodies.add(<String, dynamic>{
            ...body,
            'id': 'new-${body['season_number']}-${body['episode_number']}',
            'created_at': '2026-02-01 00:00:00.000Z',
          });
        } else if (method == 'PATCH') {
          final id = url.split('/').last;
          final match = existing.where((row) => row['id'] == id).toList();
          final base = match.isNotEmpty
              ? Map<String, dynamic>.from(match.first)
              : _storedRow(
                  (body['media_item_id'] as String?) ?? '',
                  (body['season_number'] as int?) ?? 0,
                  (body['episode_number'] as int?) ?? 0,
                  id: id,
                );
          bodies.add(<String, dynamic>{...base, ...body, 'id': id});
        } else {
          bodies.add(null);
        }
      }
      return batchJsonResponse(request, bodies);
    }
    if (request.method == 'GET') {
      return jsonResponse(request, pocketBaseList(existing));
    }
    return http.Response('', 204, request: request);
  });
}

void main() {
  group('upsertEpisodes batching', () {
    test('100 new episodes: one lookup GET + two batch POSTs of 50', () async {
      final requests = <http.Request>[];
      final client = _client(requests);

      final stored = await MediaRepository(
        client,
      ).upsertEpisodes(_episodes('series-1', count: 100));

      // 1 filtered lookup for the whole batch, then 100/50 = 2 batch calls.
      expect(requests, hasLength(3));
      final lookup = requests.first;
      expect(lookup.method, 'GET');
      expect(lookup.url.path, '/api/collections/iwatched_episodes/records');
      expect(
        lookup.url.queryParameters['filter'],
        "(media_item_id='series-1')",
      );
      expect(lookup.url.queryParameters['perPage'], '500');
      expect(lookup.url.queryParameters['sort'], 'created_at');
      expect(lookup.url.queryParameters['page'], '1');
      expect(lookup.headers['Authorization'], kTestToken);

      final batches = requests.skip(1).toList();
      expect(batches.every(isBatchRequest), isTrue);
      expect(batches.every((r) => r.method == 'POST'), isTrue);
      final chunks = batches.map(batchRequests).toList();
      expect(chunks.map((chunk) => chunk.length), <int>[50, 50]);

      // Every sub-request is a POST of the episode collection, in input order.
      final numbers = <int>[];
      for (final chunk in chunks) {
        for (final sub in chunk) {
          expect(sub['method'], 'POST');
          expect(sub['url'], '/api/collections/iwatched_episodes/records');
          final body = Map<String, dynamic>.from(sub['body'] as Map);
          expect(body['user_id'], kTestUserId);
          expect(body.containsKey('id'), isFalse);
          expect(body.containsKey('created_at'), isFalse);
          numbers.add(body['episode_number'] as int);
        }
      }
      expect(numbers, <int>[for (var n = 1; n <= 100; n++) n]);

      // Stored rows come from the batch bodies, in the order of the input.
      expect(stored, hasLength(100));
      expect(stored.map((episode) => episode.episodeNumber), <int>[
        for (var n = 1; n <= 100; n++) n,
      ]);
      expect(stored.first.id, 'new-1-1');
      expect(stored.last.id, 'new-1-100');
      expect(stored[1].watched, isTrue);
      expect(
        stored[1].watchedAt!.isAtSameMomentAs(DateTime.utc(2026, 1, 1)),
        isTrue,
      );
    });

    test(
      'existing episodes are PATCHed, new ones POSTed, order kept',
      () async {
        final requests = <http.Request>[];
        final existing = <Map<String, dynamic>>[
          for (var n = 1; n <= 10; n++) _storedRow('series-1', 1, n),
        ];
        final client = _client(requests, existing: existing);

        final stored = await MediaRepository(
          client,
        ).upsertEpisodes(_episodes('series-1', count: 60));

        final batches = requests.where(isBatchRequest).toList();
        expect(batches, hasLength(2));
        // 50 new episodes (11..60) first, then the 10 existing ones (1..10).
        final postChunk = batchRequests(batches.first);
        final patchChunk = batchRequests(batches.last);
        expect(postChunk, hasLength(50));
        expect(patchChunk, hasLength(10));
        expect(postChunk.every((sub) => sub['method'] == 'POST'), isTrue);
        expect(patchChunk.every((sub) => sub['method'] == 'PATCH'), isTrue);
        expect(
          postChunk.map((sub) => (sub['body'] as Map)['episode_number']),
          <int>[for (var n = 11; n <= 60; n++) n],
        );
        for (final sub in patchChunk) {
          final body = Map<String, dynamic>.from(sub['body'] as Map);
          final number = body['episode_number'] as int;
          expect(
            sub['url'],
            '/api/collections/iwatched_episodes/records/old-series-1-1-$number',
          );
          // PATCH never re-sends ownership; POST injects it.
          expect(body.containsKey('user_id'), isFalse);
        }
        for (final sub in postChunk) {
          expect(
            (sub['body'] as Map).containsKey('user_id'),
            isTrue,
            reason: 'POST must inject user_id',
          );
        }

        // Result order follows the input (1..60), not the POST/PATCH split.
        expect(stored, hasLength(60));
        expect(stored.map((episode) => episode.episodeNumber), <int>[
          for (var n = 1; n <= 60; n++) n,
        ]);
        expect(stored.first.id, 'old-series-1-1-1');
        expect(stored[9].id, 'old-series-1-1-10');
        expect(stored[10].id, 'new-1-11');
      },
    );

    test('lookups combine up to 15 media item ids per filtered GET', () async {
      final requests = <http.Request>[];
      final client = _client(requests);

      final episodes = <Episode>[
        for (var i = 1; i <= 16; i++)
          Episode(mediaItemId: 'm-$i', seasonNumber: 1, episodeNumber: 1),
      ];
      final stored = await MediaRepository(client).upsertEpisodes(episodes);

      final lookups = requests.where((r) => r.method == 'GET').toList();
      expect(lookups, hasLength(2));
      expect(
        lookups.first.url.queryParameters['filter'],
        '(${<String>[for (var i = 1; i <= 15; i++) "media_item_id='m-$i'"].join(' || ')})',
      );
      expect(
        lookups.last.url.queryParameters['filter'],
        "(media_item_id='m-16')",
      );
      // All 16 inserts fit into one batch.
      final batches = requests.where(isBatchRequest).toList();
      expect(batches, hasLength(1));
      expect(batchRequests(batches.single), hasLength(16));
      expect(stored, hasLength(16));
    });

    test('duplicate keys in one call are written once', () async {
      final requests = <http.Request>[];
      final client = _client(requests);

      final stored = await MediaRepository(client).upsertEpisodes(<Episode>[
        const Episode(
          mediaItemId: 'series-1',
          seasonNumber: 1,
          episodeNumber: 1,
          name: 'First',
        ),
        const Episode(
          mediaItemId: 'series-1',
          seasonNumber: 1,
          episodeNumber: 1,
          name: 'Second',
        ),
      ]);

      final batches = requests.where(isBatchRequest).toList();
      expect(batches, hasLength(1));
      final subs = batchRequests(batches.single);
      expect(subs, hasLength(1));
      expect((subs.single['body'] as Map)['name'], 'Second');
      expect(stored, hasLength(2));
    });

    test(
      'a failed batch maps to the fallback-style repository error',
      () async {
        final requests = <http.Request>[];
        final client = _client(requests, onBatch: batchFailureResponse);

        await expectLater(
          MediaRepository(
            client,
          ).upsertEpisodes(_episodes('series-1', count: 2)),
          throwsA(
            isA<MediaRepositoryException>()
                .having(
                  (error) => error.message,
                  'message',
                  'Could not save the episodes. (Batch transaction failed.)',
                )
                .having(
                  (error) => error.cause,
                  'cause',
                  isA<PocketBaseException>()
                      .having((cause) => cause.statusCode, 'statusCode', 400)
                      .having(
                        (cause) => cause.data['requests'],
                        'data.requests',
                        contains('0'),
                      ),
                ),
          ),
        );
      },
    );

    test('a failed sub-request status in a 200 array is rejected', () async {
      final client = _client(
        <http.Request>[],
        onBatch: (request) => batchJsonResponse(
          request,
          <Map<String, dynamic>?>[null],
          statuses: <int>[400],
        ),
      );

      await expectLater(
        MediaRepository(client).upsertEpisodes(_episodes('series-1')),
        throwsA(
          isA<MediaRepositoryException>().having(
            (error) => error.message,
            'message',
            contains('Could not save the episodes.'),
          ),
        ),
      );
    });

    test('an incomplete batch response is rejected', () async {
      final client = _client(
        <http.Request>[],
        onBatch: (request) =>
            batchJsonResponse(request, const <Map<String, dynamic>?>[]),
      );

      await expectLater(
        MediaRepository(client).upsertEpisodes(_episodes('series-1', count: 2)),
        throwsA(
          isA<MediaRepositoryException>().having(
            (error) => error.message,
            'message',
            'Could not save the episodes. '
                '(The server returned an incomplete batch response.)',
          ),
        ),
      );
    });
  });

  group('upsertEpisodeMetadata batching', () {
    test('PATCHes metadata only — no watched, watched_at or user_id', () async {
      final requests = <http.Request>[];
      final client = _client(
        requests,
        existing: <Map<String, dynamic>>[_storedRow('series-1', 1, 1)],
      );

      await MediaRepository(
        client,
      ).upsertEpisodeMetadata(_episodes('series-1'));

      final batch = requests.singleWhere(isBatchRequest);
      final sub = batchRequests(batch).single;
      expect(sub['method'], 'PATCH');
      final body = Map<String, dynamic>.from(sub['body'] as Map);
      expect(body.keys.toSet(), kEpisodeMetadataFields);
      expect(body.containsKey('user_id'), isFalse);
      expect(body.containsKey('watched'), isFalse);
      expect(body.containsKey('watched_at'), isFalse);
    });

    test('an empty list never touches the network', () async {
      final requests = <http.Request>[];
      final repo = MediaRepository(_client(requests));

      expect(await repo.upsertEpisodes(const <Episode>[]), isEmpty);
      expect(await repo.upsertEpisodeMetadata(const <Episode>[]), isEmpty);
      expect(requests, isEmpty);
    });
  });

  group('season batching', () {
    test('markSeasonWatched patches more than 50 episodes in chunks', () async {
      final requests = <http.Request>[];
      final existing = <Map<String, dynamic>>[
        for (var n = 1; n <= 60; n++) _storedRow('series-1', 2, n, id: 'ep-$n'),
      ];
      final client = _client(requests, existing: existing);

      final updated = await MediaRepository(
        client,
      ).markSeasonWatched('series-1', 2);

      // One filtered GET, then 60/50 → two batch PATCH calls.
      expect(requests.where((r) => r.method == 'GET'), hasLength(1));
      final batches = requests.where(isBatchRequest).toList();
      expect(batches, hasLength(2));
      final chunks = batches.map(batchRequests).toList();
      expect(chunks.map((chunk) => chunk.length), <int>[50, 10]);
      final ids = <String>[];
      for (final chunk in chunks) {
        for (final sub in chunk) {
          expect(sub['method'], 'PATCH');
          final body = Map<String, dynamic>.from(sub['body'] as Map);
          expect(body['watched'], isTrue);
          expect(body['watched_at'], isNotNull);
          ids.add((sub['url'] as String).split('/').last);
        }
      }
      expect(ids, <String>[for (var n = 1; n <= 60; n++) 'ep-$n']);

      expect(updated, hasLength(60));
      expect(updated.every((episode) => episode.watched), isTrue);
      expect(updated.map((episode) => episode.id), <String>[
        for (var n = 1; n <= 60; n++) 'ep-$n',
      ]);
    });

    test('a season without episodes sends no batch', () async {
      final requests = <http.Request>[];
      final repo = MediaRepository(_client(requests));

      expect(await repo.markSeasonWatched('series-1', 9), isEmpty);
      expect(requests, hasLength(1));
      expect(requests.single.method, 'GET');
    });
  });

  group('deleteAll batching', () {
    test('more than 100 items are deleted in chunks of 100', () async {
      final requests = <http.Request>[];
      final existing = <Map<String, dynamic>>[
        for (var i = 1; i <= 101; i++) <String, dynamic>{'id': 'item-$i'},
      ];
      final client = _client(requests, existing: existing);

      await MediaRepository(client).deleteAll();

      // Unfiltered list, no per-item lookups.
      final gets = requests.where((r) => r.method == 'GET').toList();
      expect(gets, hasLength(1));
      expect(gets.single.url.queryParameters.containsKey('filter'), isFalse);
      final batches = requests.where(isBatchRequest).toList();
      expect(batches, hasLength(2));
      final chunks = batches.map(batchRequests).toList();
      expect(chunks.map((chunk) => chunk.length), <int>[100, 1]);
      expect(chunks.first.first, <String, dynamic>{
        'method': 'DELETE',
        'url': '/api/collections/iwatched_media_items/records/item-1',
      });
      expect(
        chunks.last.single['url'],
        '/api/collections/iwatched_media_items/records/item-101',
      );
      // No individual DELETE request.
      expect(requests.where((r) => r.method == 'DELETE'), isEmpty);
    });

    test('a batch failure other than 404/405 is not masked', () async {
      final requests = <http.Request>[];
      final existing = <Map<String, dynamic>>[
        for (var i = 1; i <= 3; i++) <String, dynamic>{'id': 'item-$i'},
      ];
      final client = _client(
        requests,
        existing: existing,
        onBatch: batchFailureResponse,
      );

      await expectLater(
        MediaRepository(client).deleteAll(),
        throwsA(
          isA<MediaRepositoryException>().having(
            (error) => error.message,
            'message',
            'Could not delete your data. (Batch transaction failed.)',
          ),
        ),
      );
      expect(requests.where((r) => r.method == 'DELETE'), isEmpty);
    });
  });

  group('unload guard', () {
    test('enables before the action and releases afterwards', () async {
      final events = <String>[];
      final value = await withUnloadGuard(
        () async {
          events.add('action');
          return 42;
        },
        enable: () => events.add('enable'),
        disable: () => events.add('disable'),
      );

      expect(value, 42);
      expect(events, <String>['enable', 'action', 'disable']);
    });

    test('releases the guard when the action throws', () async {
      final events = <String>[];
      await expectLater(
        withUnloadGuard<void>(
          () async {
            events.add('action');
            throw StateError('boom');
          },
          enable: () => events.add('enable'),
          disable: () => events.add('disable'),
        ),
        throwsA(isA<StateError>()),
      );
      expect(events, <String>['enable', 'action', 'disable']);
    });

    test('the native stub hooks are safe no-ops', () {
      enableUnloadGuard();
      disableUnloadGuard();
    });

    test('the import hint is localized in German and English', () {
      const de = AppStrings(AppLanguage.de);
      const en = AppStrings(AppLanguage.en);
      expect(de.importRunningHint, 'Import läuft – Tab nicht schließen.');
      expect(de.importRunningHint, contains('Tab nicht schließen'));
      expect(en.importRunningHint, isNot(de.importRunningHint));
      expect(en.importRunningHint.toLowerCase(), contains('tab'));
    });
  });
}
