import 'package:flutter_test/flutter_test.dart';

import 'package:media_tracker/models/episode.dart';
import 'package:media_tracker/models/media_item.dart';
import 'package:media_tracker/models/reading_log_entry.dart';
import 'package:media_tracker/repositories/media_repository.dart';
import 'package:media_tracker/services/pocketbase_client.dart';

Map<String, dynamic> _bookRow() => <String, dynamic>{
  'id': '11111111-1111-1111-1111-111111111111',
  'user_id': '22222222-2222-2222-2222-222222222222',
  'kind': 'book',
  'title': 'Dune',
  'original_title': 'Dune',
  'release_year': 1965,
  'overview': 'Spice must flow.',
  'poster_url': null,
  'external_source': 'openlibrary',
  'external_id': 'OL123W',
  'authors': <dynamic>['Frank Herbert'],
  'total_pages': 412,
  'isbn': '9780441013593',
  'total_seasons': null,
  'total_episodes': null,
  'status': 'in_progress',
  // `numeric` may arrive as a string depending on the column type.
  'progress_percent': '42.50',
  'progress_current': 175,
  'started_at': '2026-01-02T03:04:05.000Z',
  'completed_at': null,
  'created_at': '2026-01-01T00:00:00.000Z',
  'updated_at': '2026-01-03T10:00:00.000Z',
};

Map<String, dynamic> _episodeRow() => <String, dynamic>{
  'id': '33333333-3333-3333-3333-333333333333',
  'user_id': '22222222-2222-2222-2222-222222222222',
  'media_item_id': '11111111-1111-1111-1111-111111111111',
  'season_number': 2,
  'episode_number': 5,
  'name': 'Breakage',
  'overview': null,
  'air_date': '2026-02-03',
  'still_url': null,
  'runtime': 47,
  'watched': true,
  'watched_at': '2026-02-04T20:15:00.000Z',
  'created_at': '2026-02-01T00:00:00.000Z',
};

void main() {
  group('MediaItem', () {
    test('fromMap maps every column', () {
      final item = MediaItem.fromMap(_bookRow());

      expect(item.id, '11111111-1111-1111-1111-111111111111');
      expect(item.kind, MediaKind.book);
      expect(item.title, 'Dune');
      expect(item.originalTitle, 'Dune');
      expect(item.releaseYear, 1965);
      expect(item.overview, 'Spice must flow.');
      expect(item.posterUrl, isNull);
      expect(item.hasPoster, isFalse);
      expect(item.externalSource, 'openlibrary');
      expect(item.externalId, 'OL123W');
      expect(item.authors, ['Frank Herbert']);
      expect(item.totalPages, 412);
      expect(item.isbn, '9780441013593');
      expect(item.totalSeasons, isNull);
      expect(item.totalEpisodes, isNull);
      expect(item.status, MediaStatus.inProgress);
      expect(item.progressPercent, 42.5);
      expect(item.progressCurrent, 175);
      expect(item.startedAt, isNotNull);
      expect(item.completedAt, isNull);
      expect(item.createdAt, isNotNull);
      expect(item.updatedAt, isNotNull);
    });

    test('toMap uses snake_case and omits null values', () {
      final item = MediaItem.fromMap(_bookRow());
      final map = item.toMap();

      expect(map['kind'], 'book');
      expect(map['status'], 'in_progress');
      expect(map['progress_percent'], 42.5);
      expect(map['authors'], ['Frank Herbert']);
      expect(map.containsKey('completed_at'), isFalse);
      expect(map.containsKey('poster_url'), isFalse);
      // Server-managed columns are only present when known.
      expect(map.containsKey('created_at'), isTrue);
    });

    test('round-trips through toMap/fromMap', () {
      final original = MediaItem.fromMap(_bookRow());
      final roundTripped = MediaItem.fromMap(original.toMap());

      expect(roundTripped.id, original.id);
      expect(roundTripped.kind, original.kind);
      expect(roundTripped.title, original.title);
      expect(roundTripped.authors, original.authors);
      expect(roundTripped.status, original.status);
      expect(roundTripped.progressPercent, original.progressPercent);
      expect(roundTripped.startedAt, original.startedAt);
    });

    test('new items default to status planned', () {
      const item = MediaItem(kind: MediaKind.series, title: 'Severance');
      expect(item.status, MediaStatus.planned);
      expect(item.toMap()['status'], 'planned');
      expect(item.toMap().containsKey('id'), isFalse);
    });

    test('copyWith only overrides the given fields', () {
      final item = MediaItem.fromMap(_bookRow());
      final updated = item.copyWith(status: MediaStatus.completed);

      expect(updated.status, MediaStatus.completed);
      expect(updated.title, item.title);
      expect(updated.authors, item.authors);
    });

    test('unknown enum values are rejected', () {
      expect(() => MediaKind.fromWire('podcast'), throwsFormatException);
      expect(() => MediaStatus.fromWire('nope'), throwsFormatException);
    });
  });

  group('Episode', () {
    test('fromMap maps every column', () {
      final episode = Episode.fromMap(_episodeRow());

      expect(episode.id, '33333333-3333-3333-3333-333333333333');
      expect(episode.mediaItemId, '11111111-1111-1111-1111-111111111111');
      expect(episode.seasonNumber, 2);
      expect(episode.episodeNumber, 5);
      expect(episode.name, 'Breakage');
      expect(episode.overview, isNull);
      expect(episode.airDate, isNotNull);
      expect(episode.airDate!.year, 2026);
      expect(episode.runtime, 47);
      expect(episode.watched, isTrue);
      expect(episode.watchedAt, isNotNull);
    });

    test('toMap keeps the date-only column as YYYY-MM-DD', () {
      final map = Episode.fromMap(_episodeRow()).toMap();

      expect(map['media_item_id'], '11111111-1111-1111-1111-111111111111');
      expect(map['season_number'], 2);
      expect(map['episode_number'], 5);
      expect(map['air_date'], '2026-02-03');
      expect(map['watched'], isTrue);
      expect(map.containsKey('overview'), isFalse);
    });
  });

  group('ReadingLogEntry', () {
    test('fromMap maps every column, accepting a stringified int', () {
      final entry = ReadingLogEntry.fromMap(<String, dynamic>{
        'id': 'log-1',
        'user_id': '22222222-2222-2222-2222-222222222222',
        'media_item_id': '11111111-1111-1111-1111-111111111111',
        // `int` may arrive as a string over PostgREST.
        'pages': '-20',
        'logged_at': '2026-05-01T12:00:00.000Z',
        'created_at': '2026-05-01T12:00:01.000Z',
      });

      expect(entry.id, 'log-1');
      expect(entry.userId, '22222222-2222-2222-2222-222222222222');
      expect(entry.mediaItemId, '11111111-1111-1111-1111-111111111111');
      expect(entry.pages, -20);
      expect(entry.loggedAt, isNotNull);
      expect(entry.loggedAt!.toUtc(), DateTime.utc(2026, 5, 1, 12));
      expect(entry.createdAt, isNotNull);
    });

    test('a row with missing fields never throws', () {
      final entry = ReadingLogEntry.fromMap(<String, dynamic>{});

      expect(entry.id, isNull);
      expect(entry.userId, isNull);
      expect(entry.mediaItemId, '');
      expect(entry.pages, 0);
      expect(entry.loggedAt, isNull);
      expect(entry.createdAt, isNull);
    });

    test('toMap omits the server-managed columns', () {
      final map = ReadingLogEntry(
        id: 'log-1',
        userId: 'user-1',
        mediaItemId: 'item-1',
        pages: -20,
        loggedAt: DateTime.utc(2026, 5, 1, 12),
        createdAt: DateTime.utc(2026, 5, 1, 12, 0, 1),
      ).toMap();

      expect(map['id'], 'log-1');
      expect(map['user_id'], 'user-1');
      expect(map['media_item_id'], 'item-1');
      expect(map['pages'], -20);
      expect(map['logged_at'], '2026-05-01T12:00:00.000Z');
    });

    test('asNew drops identity columns and keeps the reading', () {
      final entry = ReadingLogEntry(
        id: 'log-1',
        userId: 'user-1',
        mediaItemId: 'item-1',
        pages: 5,
        loggedAt: DateTime.utc(2026, 5, 1, 12),
        createdAt: DateTime.utc(2026, 5, 1, 12, 0, 1),
      ).asNew();

      expect(entry.id, isNull);
      expect(entry.userId, isNull);
      expect(entry.createdAt, isNull);
      expect(entry.mediaItemId, 'item-1');
      expect(entry.pages, 5);
      expect(entry.loggedAt, isNotNull);
      expect(entry.toMap().containsKey('id'), isFalse);
      expect(entry.toMap().containsKey('user_id'), isFalse);
    });
  });

  group('error helpers', () {
    test('describePocketBaseError explains an auth failure', () {
      final message = describePocketBaseError(
        const PocketBaseException(
          401,
          'The request requires valid record '
          'authorization.',
        ),
        fallback: 'Could not load your library.',
      );

      expect(message, contains('signing in again'));
    });

    test('describePocketBaseError maps a unique violation to a duplicate', () {
      final message = describePocketBaseError(
        const PocketBaseException(
          400,
          'Failed to create record.',
          data: <String, dynamic>{
            'external_id': <String, dynamic>{
              'code': 'validation_not_unique',
              'message': 'Value must be unique.',
            },
          },
        ),
        fallback: 'Could not add the item.',
      );

      expect(message, contains('already in your library'));
    });

    test('describePocketBaseError falls back to the generic message', () {
      final message = describePocketBaseError(
        const PocketBaseException(500, 'boom'),
        fallback: 'Could not load your library.',
      );

      expect(message, contains('Could not load your library.'));
      expect(message, contains('boom'));
    });
  });

  group('PocketBase normalization', () {
    test('empty numbers and texts of a media item become null', () {
      final row = normalizeMediaItemRow(<String, dynamic>{
        'id': 'item-1',
        'user_id': 'user-1',
        'kind': 'movie',
        'title': 'Inception',
        'original_title': '',
        'release_year': 0,
        'overview': '',
        'poster_url': '',
        'external_source': '',
        'external_id': '',
        'authors': <dynamic>[],
        'total_pages': 0,
        'isbn': '',
        'total_seasons': 0,
        'total_episodes': 0,
        'runtime': 0,
        'status': 'planned',
        'progress_percent': 0,
        'progress_current': 0,
        'started_at': '',
        'completed_at': '',
        'created_at': '2026-01-01 00:00:00.000Z',
      });

      final item = MediaItem.fromMap(row);
      expect(item.kind, MediaKind.movie);
      expect(item.title, 'Inception');
      expect(item.status, MediaStatus.planned);
      expect(item.originalTitle, isNull);
      expect(item.releaseYear, isNull);
      expect(item.overview, isNull);
      expect(item.posterUrl, isNull);
      expect(item.externalSource, isNull);
      expect(item.externalId, isNull);
      expect(item.authors, isEmpty);
      expect(item.totalPages, isNull);
      expect(item.isbn, isNull);
      expect(item.totalSeasons, isNull);
      expect(item.totalEpisodes, isNull);
      expect(item.runtime, isNull);
      expect(item.progressPercent, isNull);
      expect(item.progressCurrent, isNull);
      expect(item.startedAt, isNull);
      expect(item.completedAt, isNull);
      expect(item.createdAt, isNotNull);
    });

    test('non-zero values of a media item are kept', () {
      final row = normalizeMediaItemRow(<String, dynamic>{
        'kind': 'book',
        'title': 'Dune',
        'release_year': 1965,
        'progress_percent': 42,
        'authors': <dynamic>['Frank Herbert'],
      });

      final item = MediaItem.fromMap(row);
      expect(item.releaseYear, 1965);
      expect(item.progressPercent, 42);
      expect(item.authors, <String>['Frank Herbert']);
    });

    test('empty numbers and texts of an episode become null', () {
      final row = normalizeEpisodeRow(<String, dynamic>{
        'id': 'ep-1',
        'media_item_id': 'item-1',
        'season_number': 1,
        'episode_number': 0,
        'name': '',
        'overview': '',
        'air_date': '',
        'still_url': '',
        'runtime': 0,
        'watched': false,
        'watched_at': '',
        'created_at': '2026-01-01 00:00:00.000Z',
      });

      final episode = Episode.fromMap(row);
      expect(episode.seasonNumber, 1);
      // The identity numbers are never nulled.
      expect(episode.episodeNumber, 0);
      expect(episode.name, isNull);
      expect(episode.overview, isNull);
      expect(episode.airDate, isNull);
      expect(episode.stillUrl, isNull);
      expect(episode.runtime, isNull);
      expect(episode.watched, isFalse);
      expect(episode.watchedAt, isNull);
    });

    test('a reading-log row keeps pages 0 and clears an empty logged_at', () {
      final entry = ReadingLogEntry.fromMap(
        normalizeReadingLogRow(<String, dynamic>{
          'id': 'log-1',
          'user_id': 'user-1',
          'media_item_id': 'item-1',
          'pages': 0,
          'logged_at': '',
          'created_at': '2026-01-01 00:00:00.000Z',
        }),
      );

      expect(entry.pages, 0);
      expect(entry.loggedAt, isNull);
      expect(entry.userId, 'user-1');
    });
  });
}
