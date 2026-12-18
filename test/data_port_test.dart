import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:media_tracker/l10n/app_language.dart';
import 'package:media_tracker/l10n/app_strings.dart';
import 'package:media_tracker/main.dart';
import 'package:media_tracker/models/episode.dart';
import 'package:media_tracker/models/import_error.dart';
import 'package:media_tracker/models/media_item.dart';
import 'package:media_tracker/models/reading_log_entry.dart';
import 'package:media_tracker/providers/auth_provider.dart';
import 'package:media_tracker/providers/settings_provider.dart';
import 'package:media_tracker/providers/theme_provider.dart';
import 'package:media_tracker/repositories/media_repository.dart';
import 'package:media_tracker/services/data_port_service.dart';
import 'package:media_tracker/widgets/settings_button.dart';

// ─────────────────────────────────────────────────────────────────────────────
// fakes
// ─────────────────────────────────────────────────────────────────────────────

/// In-memory repository. Every write assigns a fresh id — exactly like the
/// database does — so the import can be checked for id remapping.
class _FakeRepository extends MediaRepository {
  _FakeRepository({
    List<MediaItem>? items,
    List<Episode>? episodes,
    List<ReadingLogEntry>? readingLog,
    this.failFetchAll = false,
    this.failDeleteAll = false,
    this.failInsert = false,
    this.failUpsert = false,
    this.failUpsertMediaItemIds = const <String>{},
    this.returnEmptyUpsert = false,
    this.failInsertReadingLog = false,
  }) : items = List<MediaItem>.of(items ?? const <MediaItem>[]),
       episodes = List<Episode>.of(episodes ?? const <Episode>[]),
       readingLog = List<ReadingLogEntry>.of(
         readingLog ?? const <ReadingLogEntry>[],
       );

  final List<MediaItem> items;
  final List<Episode> episodes;
  final List<ReadingLogEntry> readingLog;
  bool failFetchAll;
  bool failDeleteAll;
  bool failInsert;
  bool failUpsert;

  /// Media-item ids whose episode batch fails — the other items still import.
  final Set<String> failUpsertMediaItemIds;

  /// When `true`, [upsertEpisodes] returns an empty list (a test double that
  /// does not echo the stored rows).
  final bool returnEmptyUpsert;
  bool failInsertReadingLog;

  int _idCounter = 0;
  int deleteAllCalls = 0;
  int fetchEpisodesCalls = 0;
  int fetchReadingLogCalls = 0;

  /// The exact payloads handed to [insert] (before an id is assigned).
  final List<MediaItem> insertInputs = <MediaItem>[];

  /// Every batch handed to [upsertEpisodes].
  final List<List<Episode>> upsertBatches = <List<Episode>>[];

  /// Every reading-log entry handed to [insertReadingLog].
  final List<ReadingLogEntry> readingLogInserts = <ReadingLogEntry>[];

  String _newId() => 'new-${++_idCounter}';

  @override
  Future<List<MediaItem>> fetchAll() async {
    if (failFetchAll) {
      throw const MediaRepositoryException('Could not load your library.');
    }
    return List<MediaItem>.of(items);
  }

  @override
  Future<List<Episode>> fetchAllEpisodes() async {
    fetchEpisodesCalls++;
    return List<Episode>.of(episodes);
  }

  @override
  Future<List<ReadingLogEntry>> fetchReadingLog({DateTime? from}) async {
    fetchReadingLogCalls++;
    return List<ReadingLogEntry>.of(readingLog);
  }

  @override
  Future<ReadingLogEntry> insertReadingLog({
    required String mediaItemId,
    required int pages,
    DateTime? loggedAt,
  }) async {
    if (failInsertReadingLog) {
      throw const MediaRepositoryException('Could not save the reading log.');
    }
    final stored = ReadingLogEntry(
      id: 'log-${++_idCounter}',
      userId: 'me',
      mediaItemId: mediaItemId,
      pages: pages,
      loggedAt: loggedAt ?? DateTime.now(),
    );
    readingLogInserts.add(stored);
    readingLog.add(stored);
    return stored;
  }

  @override
  Future<void> deleteAll() async {
    deleteAllCalls++;
    if (failDeleteAll) {
      throw const MediaRepositoryException('Could not delete your data.');
    }
    items.clear();
    episodes.clear();
    readingLog.clear();
  }

  @override
  Future<MediaItem> insert(MediaItem item) async {
    insertInputs.add(item);
    if (failInsert) {
      throw const MediaRepositoryException('Could not add the item.');
    }
    final stored = item.copyWith(id: _newId());
    items.add(stored);
    return stored;
  }

  @override
  Future<List<Episode>> upsertEpisodes(List<Episode> episodes) async {
    upsertBatches.add(List<Episode>.of(episodes));
    if (failUpsert ||
        episodes.any(
          (episode) => failUpsertMediaItemIds.contains(episode.mediaItemId),
        )) {
      throw const MediaRepositoryException('Could not save the episodes.');
    }
    final saved = <Episode>[];
    for (final episode in episodes) {
      final stored = episode.copyWith(id: 'saved-${++_idCounter}');
      this.episodes.add(stored);
      saved.add(stored);
    }
    return returnEmptyUpsert ? const <Episode>[] : saved;
  }
}

/// Always signed in — no Supabase backend needed.
class _FakeAuth extends AuthProvider {
  @override
  AuthStatus get status => AuthStatus.signedIn;

  @override
  String? get email => 'me@example.com';

  @override
  Future<String?> requestEmailCode(String email) async => null;

  @override
  Future<String?> verifyEmailCode({
    required String email,
    required String code,
  }) async => null;

  @override
  Future<void> signOut() async {}
}

// ─────────────────────────────────────────────────────────────────────────────
// helpers
// ─────────────────────────────────────────────────────────────────────────────

final DateTime _fixedNow = DateTime.utc(2026, 9, 24, 11, 30);

DataPortService _service(
  MediaRepository repository, {
  DateTime? now,
  FileBytesLoader? fileBytesLoader,
  FileSaver? fileSaver,
  bool isWeb = true,
}) => DataPortService(
  repository: repository,
  clock: () => now ?? _fixedNow,
  fileBytesLoader: fileBytesLoader,
  fileSaver: fileSaver,
  isWeb: isWeb,
);

MediaItem _series({
  String id = 'item-1',
  String tmdbId = '705',
  String title = 'Dark',
  MediaStatus status = MediaStatus.inProgress,
  double? progress = 40,
}) => MediaItem(
  id: id,
  kind: MediaKind.series,
  title: title,
  externalSource: 'tmdb',
  externalId: tmdbId,
  totalSeasons: 1,
  status: status,
  progressPercent: progress,
  createdAt: DateTime.utc(2026, 1, 1),
  updatedAt: DateTime.utc(2026, 1, 2),
);

Episode _episode({
  String id = 'ep-1',
  String mediaItemId = 'item-1',
  int season = 1,
  int episode = 2,
  bool watched = true,
}) => Episode(
  id: id,
  mediaItemId: mediaItemId,
  seasonNumber: season,
  episodeNumber: episode,
  name: 'Episode $season-$episode',
  watched: watched,
  watchedAt: watched ? DateTime.utc(2026, 2, 1) : null,
  createdAt: DateTime.utc(2026, 1, 5),
);

ReadingLogEntry _logEntry({
  String id = 'log-1',
  String mediaItemId = 'item-1',
  int pages = 40,
  DateTime? loggedAt,
}) => ReadingLogEntry(
  id: id,
  userId: 'user-old',
  mediaItemId: mediaItemId,
  pages: pages,
  loggedAt: loggedAt ?? DateTime.utc(2026, 3, 1, 8),
  createdAt: DateTime.utc(2026, 3, 1, 8, 1),
);

Uint8List _bytes(Object json) =>
    Uint8List.fromList(utf8.encode(json is String ? json : jsonEncode(json)));

Matcher _throwsCode(ImportErrorCode code) => throwsA(
  isA<ImportFormatException>().having((error) => error.code, 'code', code),
);

/// Minimal provider tree around the settings gear, with an injected
/// [DataPortService] so export/import never touch a browser or file picker.
Future<void> _pumpSettingsShell(
  WidgetTester tester,
  DataPortService service, {
  AppLanguage language = AppLanguage.en,
}) async {
  final settings = SettingsProvider(initial: language);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
        ChangeNotifierProvider<SettingsProvider>.value(value: settings),
        ChangeNotifierProvider<AuthProvider>.value(value: _FakeAuth()),
      ],
      child: MaterialApp(
        home: Scaffold(
          appBar: AppBar(actions: [SettingsButton(dataPortService: service)]),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openSheetAndExport(
  WidgetTester tester,
  String exportLabel,
) async {
  await tester.tap(find.byIcon(Icons.settings));
  await tester.pumpAndSettle();
  final row = find.text(exportLabel);
  await tester.ensureVisible(row);
  await tester.tap(row);
  await tester.pumpAndSettle();
}

// ─────────────────────────────────────────────────────────────────────────────
// tests
// ─────────────────────────────────────────────────────────────────────────────

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('export', () {
    test('builds the versioned JSON document with all items and episodes', () {
      final service = _service(_FakeRepository());
      final map = service.buildExportMap(
        [_series()],
        [_episode(), _episode(id: 'ep-2', episode: 3, watched: false)],
      );

      expect(map['format'], 'media-tracker-export');
      expect(map['version'], 1);
      expect(map['exportedAt'], '2026-09-24T11:30:00.000Z');
      expect(map['mediaItems'], hasLength(1));
      expect(map['episodes'], hasLength(2));
      expect(map['counts'], <String, int>{
        'mediaItems': 1,
        'episodes': 2,
        'readingLog': 0,
      });

      final item = (map['mediaItems'] as List).single as Map<String, dynamic>;
      expect(item['id'], 'item-1');
      expect(item['kind'], 'series');
      expect(item['external_source'], 'tmdb');
      expect(item['status'], 'in_progress');

      final episodes = map['episodes'] as List;
      final first = episodes.first as Map<String, dynamic>;
      expect(first['media_item_id'], 'item-1');
      expect(first['watched'], isTrue);
      expect(first['watched_at'], isNotNull);
      final second = episodes.last as Map<String, dynamic>;
      expect(second['watched'], isFalse);
      expect(second.containsKey('watched_at'), isFalse);
    });

    test('serialises an empty library without crashing', () {
      final service = _service(_FakeRepository());
      final map = service.buildExportMap(
        const <MediaItem>[],
        const <Episode>[],
      );
      expect(map['mediaItems'], isEmpty);
      expect(map['episodes'], isEmpty);
      expect(map['readingLog'], isEmpty);
      expect(map['counts'], <String, int>{
        'mediaItems': 0,
        'episodes': 0,
        'readingLog': 0,
      });
    });

    test('writes the reading log rows with PostgREST column names', () {
      final service = _service(_FakeRepository());
      final map = service.buildExportMap(
        [_series()],
        const <Episode>[],
        readingLog: [
          _logEntry(pages: 80, loggedAt: DateTime.utc(2026, 3, 2, 9, 15)),
          _logEntry(id: 'log-2', pages: -20),
        ],
      );

      final log = map['readingLog'] as List;
      expect(log, hasLength(2));
      expect(map['counts'], <String, int>{
        'mediaItems': 1,
        'episodes': 0,
        'readingLog': 2,
      });
      final first = log.first as Map<String, dynamic>;
      expect(first['id'], 'log-1');
      expect(first['user_id'], 'user-old');
      expect(first['media_item_id'], 'item-1');
      expect(first['pages'], 80);
      expect(first['logged_at'], '2026-03-02T09:15:00.000Z');
      expect(first['created_at'], isNotNull);
      expect((log.last as Map<String, dynamic>)['pages'], -20);
    });

    test('exportData fetches and includes the reading log', () async {
      final repository = _FakeRepository(
        items: [_series()],
        episodes: [_episode()],
        readingLog: [_logEntry()],
      );
      Uint8List? fileBytes;
      final service = _service(
        repository,
        fileSaver: (_, bytes) async {
          fileBytes = bytes;
          return true;
        },
      );

      final result = await service.exportData();

      expect(result.isSuccess, isTrue);
      expect(repository.fetchReadingLogCalls, 1);
      final decoded =
          jsonDecode(utf8.decode(fileBytes!)) as Map<String, dynamic>;
      expect(decoded['readingLog'], hasLength(1));
      final row =
          (decoded['readingLog'] as List).single as Map<String, dynamic>;
      expect(row['media_item_id'], 'item-1');
      expect(row['pages'], 40);
      expect(row['logged_at'], '2026-03-01T08:00:00.000Z');
    });

    test('file name follows media_tracker_export_<date>_<time>.json', () {
      expect(
        DataPortService.exportFileName(DateTime(2026, 9, 24, 11, 30)),
        'media_tracker_export_2026-09-24_1130.json',
      );
      expect(
        DataPortService.exportFileName(DateTime(2026, 1, 5, 9, 7)),
        'media_tracker_export_2026-01-05_0907.json',
      );
    });

    test('exportData hands the JSON to the injected saver', () async {
      final repository = _FakeRepository(
        items: [_series()],
        episodes: [_episode()],
      );
      String? fileName;
      Uint8List? fileBytes;
      final service = _service(
        repository,
        fileSaver: (name, bytes) async {
          fileName = name;
          fileBytes = bytes;
          return true;
        },
      );

      final result = await service.exportData();

      expect(result.isSuccess, isTrue);
      expect(repository.fetchEpisodesCalls, 1);
      expect(fileName, 'media_tracker_export_2026-09-24_1130.json');
      final decoded =
          jsonDecode(utf8.decode(fileBytes!)) as Map<String, dynamic>;
      expect(decoded['format'], 'media-tracker-export');
      expect(decoded['mediaItems'], hasLength(1));
      expect(decoded['episodes'], hasLength(1));
    });

    test('a cancelled save reports cancelled', () async {
      final service = _service(
        _FakeRepository(),
        fileSaver: (_, _) async => false,
      );
      final result = await service.exportData();
      expect(result.status, ExportStatus.cancelled);
    });

    test('a failing load is reported, never thrown', () async {
      final service = _service(_FakeRepository(failFetchAll: true));
      final result = await service.exportData();
      expect(result.status, ExportStatus.failure);
      expect(result.error, isNotNull);
      expect(result.warningSeries, 0);
    });

    test('counts series that have progress but no episode rows', () {
      const movie = MediaItem(
        id: 'movie-1',
        kind: MediaKind.movie,
        title: 'Inception',
        status: MediaStatus.completed,
        progressPercent: 100,
      );
      final items = [
        _series(id: 'tracked-no-rows'),
        _series(
          id: 'completed-no-rows',
          status: MediaStatus.completed,
          progress: 100,
        ),
        _series(
          id: 'dropped-no-rows',
          status: MediaStatus.dropped,
          progress: 0,
        ),
        _series(id: 'progress-only', status: MediaStatus.planned, progress: 10),
        _series(
          id: 'planned-no-rows',
          status: MediaStatus.planned,
          progress: 0,
        ),
        _series(
          id: 'planned-null',
          status: MediaStatus.planned,
          progress: null,
        ),
        _series(id: 'has-rows'),
        movie,
      ];
      final episodes = [
        _episode(id: 'ep-has-rows', mediaItemId: 'has-rows'),
        _episode(id: 'ep-movie', mediaItemId: 'movie-1'),
      ];

      expect(exportWarningSeries(items, episodes), 4);
    });

    test('exportWarningSeries is zero when every tracked series has rows', () {
      expect(
        exportWarningSeries(
          [_series(id: 'item-1')],
          [_episode(mediaItemId: 'item-1')],
        ),
        0,
      );
      expect(exportWarningSeries(const <MediaItem>[], const <Episode>[]), 0);
    });

    test(
      'exportData reports the warning count of series without episodes',
      () async {
        final repository = _FakeRepository(
          items: [
            _series(id: 'no-rows'),
            _series(id: 'with-rows'),
            _series(id: 'planned', status: MediaStatus.planned, progress: 0),
          ],
          episodes: [_episode(mediaItemId: 'with-rows')],
        );
        final service = _service(repository, fileSaver: (_, _) async => true);

        final result = await service.exportData();

        expect(result.isSuccess, isTrue);
        expect(result.warningSeries, 1);
        expect(result.toString(), contains('warningSeries: 1'));
      },
    );

    test('exportData has no warning when all series carry episodes', () async {
      final repository = _FakeRepository(
        items: [_series()],
        episodes: [_episode()],
      );
      final service = _service(repository, fileSaver: (_, _) async => true);
      final result = await service.exportData();
      expect(result.isSuccess, isTrue);
      expect(result.warningSeries, 0);
    });
  });

  group('import — reading the file', () {
    test('parses a valid export', () {
      final service = _service(_FakeRepository());
      final valid = service.buildExportMap([_series()], [_episode()]);
      final parsed = service.parseExport(_bytes(valid));
      expect(parsed['format'], 'media-tracker-export');
    });

    test('returns null when the picker is cancelled', () async {
      final service = _service(
        _FakeRepository(),
        fileBytesLoader: () async => null,
      );
      expect(await service.pickAndParseJson(), isNull);
    });

    test('pickAndParseJson decodes the picked bytes', () async {
      final service = _service(
        _FakeRepository(),
        fileBytesLoader: () async => _bytes(
          jsonEncode(<String, dynamic>{
            'format': 'media-tracker-export',
            'version': 1,
            'mediaItems': <Object?>[],
            'episodes': <Object?>[],
          }),
        ),
      );
      final parsed = await service.pickAndParseJson();
      expect(parsed, isNotNull);
      expect(parsed!['version'], 1);
    });

    test('rejects an empty file', () {
      final service = _service(_FakeRepository());
      expect(
        () => service.parseExport(Uint8List(0)),
        _throwsCode(ImportErrorCode.emptyFile),
      );
      expect(
        () => service.parseExport(_bytes('   \n ')),
        _throwsCode(ImportErrorCode.emptyFile),
      );
    });

    test('rejects invalid JSON and invalid UTF-8', () {
      final service = _service(_FakeRepository());
      expect(
        () => service.parseExport(_bytes('not json at all')),
        _throwsCode(ImportErrorCode.invalidJson),
      );
      expect(
        () => service.parseExport(Uint8List.fromList(<int>[0xff, 0xfe, 0xfd])),
        _throwsCode(ImportErrorCode.invalidJson),
      );
    });

    test('rejects a non-object root', () {
      final service = _service(_FakeRepository());
      expect(
        () => service.parseExport(_bytes('[1, 2, 3]')),
        _throwsCode(ImportErrorCode.notJsonObject),
      );
    });

    test('rejects a wrong format marker', () {
      final service = _service(_FakeRepository());
      final map = <String, dynamic>{
        'format': 'habit-doc-export',
        'version': 1,
        'mediaItems': <Object?>[],
        'episodes': <Object?>[],
      };
      expect(
        () => service.parseExport(_bytes(map)),
        _throwsCode(ImportErrorCode.wrongFormat),
      );
    });

    test('rejects an unsupported version', () {
      final service = _service(_FakeRepository());
      for (final version in <Object?>[2, '2', null]) {
        final map = <String, dynamic>{
          'format': 'media-tracker-export',
          'version': version,
          'mediaItems': <Object?>[],
          'episodes': <Object?>[],
        };
        expect(
          () => service.parseExport(_bytes(map)),
          _throwsCode(ImportErrorCode.unsupportedVersion),
          reason: 'version: $version',
        );
      }
    });

    test('rejects missing lists', () {
      final service = _service(_FakeRepository());
      expect(
        () => service.parseExport(
          _bytes(<String, dynamic>{
            'format': 'media-tracker-export',
            'version': 1,
            'episodes': <Object?>[],
          }),
        ),
        _throwsCode(ImportErrorCode.missingMediaItems),
      );
      expect(
        () => service.parseExport(
          _bytes(<String, dynamic>{
            'format': 'media-tracker-export',
            'version': 1,
            'mediaItems': <Object?>[],
          }),
        ),
        _throwsCode(ImportErrorCode.missingEpisodes),
      );
      expect(
        () => service.parseExport(
          _bytes(<String, dynamic>{
            'format': 'media-tracker-export',
            'version': 1,
            'mediaItems': 'oops',
            'episodes': <Object?>[],
          }),
        ),
        _throwsCode(ImportErrorCode.missingMediaItems),
      );
    });

    test('rejects a readingLog that is not a list', () {
      final service = _service(_FakeRepository());
      for (final bad in <Object?>[
        'oops',
        42,
        <String, Object?>{'a': 1},
        null,
      ]) {
        expect(
          () => service.parseExport(
            _bytes(<String, dynamic>{
              'format': 'media-tracker-export',
              'version': 1,
              'mediaItems': <Object?>[],
              'episodes': <Object?>[],
              'readingLog': bad,
            }),
          ),
          _throwsCode(ImportErrorCode.invalidReadingLog),
          reason: 'readingLog: $bad',
        );
      }
    });

    test('accepts a legacy export without readingLog', () async {
      final service = _service(_FakeRepository());
      final legacy = <String, dynamic>{
        'format': 'media-tracker-export',
        'version': 1,
        'mediaItems': <Object?>[
          <String, dynamic>{'id': 'old-1', 'kind': 'book', 'title': 'Dune'},
        ],
        'episodes': <Object?>[],
      };

      final parsed = service.parseExport(_bytes(legacy));
      final repository = _FakeRepository();
      final result = await _service(
        repository,
      ).importData(parsed, overwrite: false);

      expect(result.isSuccess, isTrue);
      expect(result.itemsAdded, 1);
      expect(result.readingLogAdded, 0);
      expect(result.errors, 0);
      expect(repository.readingLogInserts, isEmpty);
    });

    test(
      'ignores the informational counts and unknown top-level keys',
      () async {
        final export = <String, dynamic>{
          ..._service(
            _FakeRepository(),
          ).buildExportMap([_series()], [_episode()]),
          'counts': <String, dynamic>{'mediaItems': 99, 'episodes': 0},
          'someFutureField': true,
        };
        final repository = _FakeRepository();

        final result = await _service(
          repository,
        ).importData(export, overwrite: false);

        // The lists decide what is imported, never the `counts` object.
        expect(result.isSuccess, isTrue);
        expect(result.itemsAdded, 1);
        expect(result.episodesAdded, 1);
        expect(result.errors, 0);
      },
    );
  });

  group('import — writing the data', () {
    test('merge adds everything and remaps ids + episode links', () async {
      final seed = _service(_FakeRepository());
      final export = seed.buildExportMap(
        [_series()],
        [_episode(), _episode(id: 'ep-2', season: 1, episode: 3)],
      );

      final repository = _FakeRepository();
      final service = _service(repository);
      final result = await service.importData(export, overwrite: false);

      expect(result.isSuccess, isTrue);
      expect(result.itemsAdded, 1);
      expect(result.itemsSkipped, 0);
      expect(result.episodesAdded, 2);
      expect(result.errors, 0);

      // The exported id / user_id / timestamps are never carried over.
      expect(repository.insertInputs.single.id, isNull);
      expect(repository.insertInputs.single.createdAt, isNull);
      expect(repository.insertInputs.single.updatedAt, isNull);

      // The stored item got a fresh id…
      expect(repository.items.single.id, 'new-1');
      expect(repository.items.single.externalId, '705');

      // …and both episodes point at it, with the watch state preserved.
      final batch = repository.upsertBatches.single;
      expect(batch, hasLength(2));
      for (final episode in batch) {
        expect(episode.id, isNull);
        expect(episode.mediaItemId, 'new-1');
        expect(episode.watched, isTrue);
        expect(episode.watchedAt, DateTime.utc(2026, 2, 1).toLocal());
      }
    });

    test('merge skips items already tracked by external id', () async {
      final repository = _FakeRepository(items: [_series(id: 'existing')]);
      final export = _service(
        _FakeRepository(),
      ).buildExportMap([_series()], [_episode()]);

      final result = await _service(
        repository,
      ).importData(export, overwrite: false);

      expect(result.itemsAdded, 0);
      expect(result.itemsSkipped, 1);
      // The skipped item's episodes have nowhere to go.
      expect(result.episodesAdded, 0);
      expect(repository.insertInputs, isEmpty);
      expect(repository.upsertBatches, isEmpty);
      expect(repository.items, hasLength(1));
    });

    test('merge always adds items without external ids', () async {
      final repository = _FakeRepository();
      final export = _service(_FakeRepository()).buildExportMap([
        const MediaItem(kind: MediaKind.book, title: 'Dune'),
      ], const <Episode>[]);

      final result = await _service(
        repository,
      ).importData(export, overwrite: false);

      expect(result.itemsAdded, 1);
      expect(result.itemsSkipped, 0);
      expect(repository.items.single.title, 'Dune');
    });

    test('overwrite deletes everything first', () async {
      final repository = _FakeRepository(
        items: [_series(id: 'old-1', tmdbId: '999')],
        episodes: [_episode(id: 'old-ep', mediaItemId: 'old-1')],
      );
      final export = _service(
        _FakeRepository(),
      ).buildExportMap([_series()], [_episode()]);

      final result = await _service(
        repository,
      ).importData(export, overwrite: true);

      expect(repository.deleteAllCalls, 1);
      expect(result.itemsAdded, 1);
      expect(result.itemsSkipped, 0);
      expect(result.episodesAdded, 1);
      // The old item is gone, only the freshly imported one remains.
      expect(repository.items.single.id, 'new-1');
      expect(repository.items.single.externalId, '705');
    });

    test('remaps two items and routes each episode correctly', () async {
      final export = _service(_FakeRepository()).buildExportMap(
        [
          _series(id: 'old-a', tmdbId: '1', title: 'A'),
          _series(id: 'old-b', tmdbId: '2', title: 'B'),
        ],
        [
          _episode(id: 'ep-a', mediaItemId: 'old-a', watched: true),
          _episode(id: 'ep-b', mediaItemId: 'old-b', watched: false),
        ],
      );

      final repository = _FakeRepository();
      final result = await _service(
        repository,
      ).importData(export, overwrite: false);

      expect(result.itemsAdded, 2);
      final byExternal = <String, MediaItem>{
        for (final item in repository.items) item.externalId!: item,
      };
      expect(byExternal.keys, containsAll(<String>['1', '2']));

      // Episodes are written per media item, each in its own batch.
      expect(repository.upsertBatches, hasLength(2));
      final watchState = <String, bool>{
        for (final batch in repository.upsertBatches)
          for (final episode in batch) episode.mediaItemId: episode.watched,
      };
      expect(watchState[byExternal['1']!.id], isTrue);
      expect(watchState[byExternal['2']!.id], isFalse);
      for (final batch in repository.upsertBatches) {
        expect(
          batch.map((episode) => episode.mediaItemId).toSet(),
          hasLength(1),
        );
      }
    });

    test(
      'one failing series batch does not drop the other series episodes',
      () async {
        final export = _service(_FakeRepository()).buildExportMap(
          [
            _series(id: 'old-a', tmdbId: '1', title: 'A'),
            _series(id: 'old-b', tmdbId: '2', title: 'B'),
          ],
          [
            _episode(id: 'ep-a1', mediaItemId: 'old-a'),
            _episode(id: 'ep-a2', mediaItemId: 'old-a'),
            _episode(id: 'ep-b', mediaItemId: 'old-b'),
          ],
        );
        // The first inserted item gets `new-1`; its episode write fails.
        final repository = _FakeRepository(
          failUpsertMediaItemIds: const <String>{'new-1'},
        );

        final result = await _service(
          repository,
        ).importData(export, overwrite: false);

        expect(result.isSuccess, isTrue);
        expect(result.itemsAdded, 2);
        // Only the failing series counts as an error…
        expect(result.errors, 1);
        // …and the other series' episode still arrives.
        expect(result.episodesAdded, 1);
        expect(repository.episodes, hasLength(1));
        expect(repository.episodes.single.mediaItemId, 'new-2');
        expect(repository.upsertBatches.map((batch) => batch.length), <int>[
          2,
          1,
        ]);
      },
    );

    test(
      'falls back to the group size when upsertEpisodes returns no rows',
      () async {
        final export = _service(_FakeRepository()).buildExportMap(
          [
            _series(id: 'old-a', tmdbId: '1', title: 'A'),
            _series(id: 'old-b', tmdbId: '2', title: 'B'),
          ],
          [
            _episode(id: 'ep-a1', mediaItemId: 'old-a'),
            _episode(id: 'ep-a2', mediaItemId: 'old-a'),
            _episode(id: 'ep-b', mediaItemId: 'old-b'),
          ],
        );
        final repository = _FakeRepository(returnEmptyUpsert: true);

        final result = await _service(
          repository,
        ).importData(export, overwrite: false);

        expect(result.isSuccess, isTrue);
        expect(result.errors, 0);
        expect(result.episodesAdded, 3);
      },
    );

    test('counts bad rows as errors instead of crashing', () async {
      final repository = _FakeRepository();
      final service = _service(repository);
      final result = await service.importData(<String, dynamic>{
        'format': 'media-tracker-export',
        'version': 1,
        'mediaItems': <Object?>[
          'not an object',
          <String, dynamic>{'kind': 'podcast', 'title': 'Unknown kind'},
          <String, dynamic>{'kind': 'movie', 'title': 'Inception'},
        ],
        'episodes': <Object?>[
          42,
          <String, dynamic>{
            'media_item_id': 'not-in-export',
            'season_number': 1,
            'episode_number': 1,
          },
        ],
      }, overwrite: false);

      expect(result.isSuccess, isTrue);
      expect(result.itemsAdded, 1);
      // The non-object, the unknown kind and the non-object episode.
      expect(result.errors, 3);
      // The orphan episode is silently skipped (its parent is not there).
      expect(result.episodesAdded, 0);
    });

    test('a hard failure is reported, not thrown', () async {
      final service = _service(_FakeRepository(failDeleteAll: true));
      final export = service.buildExportMap([_series()], const <Episode>[]);
      final result = await service.importData(export, overwrite: true);
      expect(result.isSuccess, isFalse);
      expect(result.error, contains('delete'));
    });

    test('a failing insert counts as an error', () async {
      final repository = _FakeRepository(failInsert: true);
      final export = _service(
        _FakeRepository(),
      ).buildExportMap([_series()], [_episode()]);
      final result = await _service(
        repository,
      ).importData(export, overwrite: false);
      expect(result.itemsAdded, 0);
      expect(result.errors, 1);
      expect(result.episodesAdded, 0);
      expect(result.isSuccess, isTrue);
    });

    test('a failing episode batch is counted as an error', () async {
      final repository = _FakeRepository(failUpsert: true);
      final export = _service(
        _FakeRepository(),
      ).buildExportMap([_series()], [_episode()]);
      final result = await _service(
        repository,
      ).importData(export, overwrite: false);
      expect(result.itemsAdded, 1);
      expect(result.episodesAdded, 0);
      expect(result.errors, 1);
      expect(result.isSuccess, isTrue);
    });

    test(
      'overwrite round-trip keeps reading log entries with remapped ids',
      () async {
        final export = _service(_FakeRepository()).buildExportMap(
          [_series(id: 'old-book')],
          const <Episode>[],
          readingLog: [
            _logEntry(
              id: 'log-a',
              mediaItemId: 'old-book',
              pages: 60,
              loggedAt: DateTime.utc(2026, 3, 2, 9, 15),
            ),
            _logEntry(
              id: 'log-b',
              mediaItemId: 'old-book',
              pages: -10,
              loggedAt: DateTime.utc(2026, 3, 3, 7, 30),
            ),
          ],
        );
        final repository = _FakeRepository(
          items: [_series(id: 'stale', tmdbId: '1234')],
          readingLog: [_logEntry(id: 'stale-log', mediaItemId: 'stale')],
        );

        final result = await _service(
          repository,
        ).importData(export, overwrite: true);

        expect(result.isSuccess, isTrue);
        expect(result.itemsAdded, 1);
        expect(result.readingLogAdded, 2);
        expect(result.errors, 0);

        final newId = repository.items.single.id!;
        expect(newId, isNot('old-book'));
        expect(repository.readingLogInserts, hasLength(2));
        for (final entry in repository.readingLogInserts) {
          expect(entry.mediaItemId, newId);
          // The exported id / user_id are never carried over.
          expect(entry.id, isNot('log-a'));
          expect(entry.id, isNot('log-b'));
          expect(entry.userId, 'me');
        }
        expect(repository.readingLogInserts.first.pages, 60);
        expect(
          repository.readingLogInserts.first.loggedAt,
          DateTime.utc(2026, 3, 2, 9, 15).toLocal(),
        );
        expect(repository.readingLogInserts.last.pages, -10);
        expect(
          repository.readingLogInserts.last.loggedAt,
          DateTime.utc(2026, 3, 3, 7, 30).toLocal(),
        );
        // The stale entry was deleted first, only the two imported ones remain.
        expect(repository.readingLog, hasLength(2));
      },
    );

    test('merge silently skips reading log entries of tracked items', () async {
      final repository = _FakeRepository(items: [_series(id: 'existing')]);
      final export = _service(_FakeRepository()).buildExportMap(
        [_series()],
        const <Episode>[],
        readingLog: [
          _logEntry(mediaItemId: 'item-1'),
          _logEntry(id: 'log-2', mediaItemId: 'item-1', pages: 25),
        ],
      );

      final result = await _service(
        repository,
      ).importData(export, overwrite: false);

      expect(result.itemsAdded, 0);
      expect(result.itemsSkipped, 1);
      expect(result.readingLogAdded, 0);
      expect(result.errors, 0);
      expect(repository.readingLogInserts, isEmpty);
    });

    test('counts bad reading log rows as errors and skips orphans', () async {
      final repository = _FakeRepository();
      final result = await _service(repository).importData(<String, dynamic>{
        'format': 'media-tracker-export',
        'version': 1,
        'mediaItems': <Object?>[
          <String, dynamic>{'id': 'old-1', 'kind': 'book', 'title': 'Dune'},
        ],
        'episodes': <Object?>[],
        'readingLog': <Object?>[
          'not an object',
          <String, dynamic>{'media_item_id': 'not-in-export', 'pages': 10},
          <String, dynamic>{
            'media_item_id': 'old-1',
            'pages': 30,
            'logged_at': '2026-04-05T06:07:08.000Z',
          },
        ],
      }, overwrite: false);

      expect(result.isSuccess, isTrue);
      expect(result.itemsAdded, 1);
      expect(result.readingLogAdded, 1);
      expect(result.errors, 1);
      final inserted = repository.readingLogInserts.single;
      expect(inserted.mediaItemId, repository.items.single.id);
      expect(inserted.pages, 30);
      expect(inserted.loggedAt, DateTime.utc(2026, 4, 5, 6, 7, 8).toLocal());
    });

    test('a failing reading log insert counts as an error', () async {
      final repository = _FakeRepository(failInsertReadingLog: true);
      final export = _service(_FakeRepository()).buildExportMap(
        [_series()],
        const <Episode>[],
        readingLog: [_logEntry()],
      );

      final result = await _service(
        repository,
      ).importData(export, overwrite: false);

      expect(result.itemsAdded, 1);
      expect(result.readingLogAdded, 0);
      expect(result.errors, 1);
      expect(result.isSuccess, isTrue);
      expect(result.toString(), contains('readingLogAdded: 0'));
    });
  });

  group('localization', () {
    const de = AppStrings(AppLanguage.de);
    const en = AppStrings(AppLanguage.en);

    test('every import error code has localized copy in both languages', () {
      for (final code in ImportErrorCode.values) {
        final german = de.importErrorMessage(code);
        final english = en.importErrorMessage(code);
        expect(german.trim(), isNotEmpty, reason: code.name);
        expect(english.trim(), isNotEmpty, reason: code.name);
        expect(german, isNot(code.name), reason: code.name);
        expect(german, isNot(english), reason: code.name);
      }
    });

    test('the summary string injects the counters', () {
      expect(
        en.importSummary(12, 3, 40, 0),
        '12 added, 3 skipped, 40 episodes, 0 errors',
      );
      expect(
        de.importSummary(12, 3, 40, 0),
        '12 hinzugefügt, 3 übersprungen, 40 Folgen, 0 Fehler',
      );
    });

    test('the export warning names the count in both languages', () {
      expect(de.exportWarningTitle, 'Hinweis zum Export');
      expect(en.exportWarningTitle, 'Export note');
      expect(
        de.exportWarningMessage(2),
        'Für 2 Serien ist kein Folgen-Stand gespeichert – exportiert wurde nur '
        'der Serien-Fortschritt. Der Export enthält für diese Serien keine '
        'Folgen.',
      );
      expect(
        en.exportWarningMessage(2),
        'No episode data is stored for 2 series – only the series progress '
        'was exported. The export contains no episodes for them.',
      );
    });

    test('the reading log summary and error copy exist in both languages', () {
      expect(en.importReadingLogSummary(0), 'Reading log: 0 entries');
      expect(de.importReadingLogSummary(2), 'Lese-Log: 2 Einträge');
      expect(
        de.importReadingLogSummary(2),
        isNot(en.importReadingLogSummary(2)),
      );
      expect(
        de.importErrorMessage(ImportErrorCode.invalidReadingLog),
        isNot(en.importErrorMessage(ImportErrorCode.invalidReadingLog)),
      );
    });

    test('the new settings strings differ between the languages', () {
      final pairs = <(String, String)>[
        (de.dataExport, en.dataExport),
        (de.dataExportSubtitle, en.dataExportSubtitle),
        (de.dataImport, en.dataImport),
        (de.dataImportSubtitle, en.dataImportSubtitle),
        (de.exporting, en.exporting),
        (de.exportDone, en.exportDone),
        (de.exportWarningTitle, en.exportWarningTitle),
        (de.exportWarningMessage(3), en.exportWarningMessage(3)),
        (de.exportFailedTitle, en.exportFailedTitle),
        (de.exportCancelled, en.exportCancelled),
        (de.importing, en.importing),
        (de.importModeTitle, en.importModeTitle),
        (de.importModeMessage, en.importModeMessage),
        (de.importMerge, en.importMerge),
        (de.importOverwrite, en.importOverwrite),
        (de.importOverwriteConfirmTitle, en.importOverwriteConfirmTitle),
        (de.importOverwriteConfirmMessage, en.importOverwriteConfirmMessage),
        (de.importOverwriteConfirmAction, en.importOverwriteConfirmAction),
        (de.importFailedTitle, en.importFailedTitle),
        (de.importUnknownError, en.importUnknownError),
      ];
      for (final (german, english) in pairs) {
        expect(german.trim(), isNotEmpty);
        expect(english.trim(), isNotEmpty);
        expect(german, isNot(english));
      }
      expect(de.dataExport, 'Daten exportieren');
      expect(en.dataExport, 'Export data');
      expect(de.importMerge, 'Zusammenführen');
      expect(en.importOverwrite, 'Overwrite');
    });
  });

  group('settings sheet', () {
    testWidgets('offers export and import', (tester) async {
      await tester.pumpWidget(
        MediaTrackerApp(
          themeProvider: ThemeProvider(),
          settingsProvider: SettingsProvider(initial: AppLanguage.en),
          authProvider: _FakeAuth(),
          repository: _FakeRepository(),
        ),
      );
      await tester.pump();

      await tester.tap(find.byIcon(Icons.settings));
      await tester.pumpAndSettle();

      expect(find.text('Export data'), findsOneWidget);
      expect(find.text('Import data'), findsOneWidget);
    });

    testWidgets('renders the German labels too', (tester) async {
      await tester.pumpWidget(
        MediaTrackerApp(
          themeProvider: ThemeProvider(),
          settingsProvider: SettingsProvider(),
          authProvider: _FakeAuth(),
          repository: _FakeRepository(),
        ),
      );
      await tester.pump();

      await tester.tap(find.byIcon(Icons.settings));
      await tester.pumpAndSettle();

      expect(find.text('Daten exportieren'), findsOneWidget);
      expect(find.text('Daten importieren'), findsOneWidget);
    });
  });

  group('settings sheet export warning', () {
    testWidgets('warns in a dialog when a series has no episode data', (
      tester,
    ) async {
      final repository = _FakeRepository(items: [_series()]);
      final service = _service(repository, fileSaver: (_, _) async => true);
      await _pumpSettingsShell(tester, service);

      await _openSheetAndExport(tester, 'Export data');

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Export note'), findsOneWidget);
      expect(
        find.text(
          'No episode data is stored for 1 series – only the series progress '
          'was exported. The export contains no episodes for them.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(FilledButton, 'OK'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Export complete'), findsOneWidget);
    });

    testWidgets('shows the German warning copy', (tester) async {
      final repository = _FakeRepository(
        items: [
          _series(id: 'a'),
          _series(id: 'b', tmdbId: '706'),
        ],
      );
      final service = _service(repository, fileSaver: (_, _) async => true);
      await _pumpSettingsShell(tester, service, language: AppLanguage.de);

      await _openSheetAndExport(tester, 'Daten exportieren');

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Hinweis zum Export'), findsOneWidget);
      expect(
        find.text(
          'Für 2 Serien ist kein Folgen-Stand gespeichert – exportiert wurde '
          'nur der Serien-Fortschritt. Der Export enthält für diese Serien '
          'keine Folgen.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows no dialog when every series has episodes', (
      tester,
    ) async {
      final repository = _FakeRepository(
        items: [_series()],
        episodes: [_episode()],
      );
      final service = _service(repository, fileSaver: (_, _) async => true);
      await _pumpSettingsShell(tester, service);

      await _openSheetAndExport(tester, 'Export data');

      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Export complete'), findsOneWidget);
    });
  });
}
