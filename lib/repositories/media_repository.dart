import '../models/episode.dart';
import '../models/json_utils.dart';
import '../models/media_item.dart';
import '../models/reading_log_entry.dart';
import '../services/pocketbase_client.dart';

/// A backend failure translated into a message that is safe to show the user.
class MediaRepositoryException implements Exception {
  const MediaRepositoryException(this.message, {this.cause});

  /// User-facing, English message.
  final String message;

  /// The original error, kept for logging / debugging.
  final Object? cause;

  @override
  String toString() =>
      'MediaRepositoryException: $message${cause == null ? '' : ' ($cause)'}';
}

/// PocketBase collection holding the library items (`media_items`).
const String kMediaItemsCollection = 'iwatched_media_items';

/// PocketBase collection holding the cached episodes (`episodes`).
const String kEpisodesCollection = 'iwatched_episodes';

/// PocketBase collection holding the reading log (`reading_log`).
const String kReadingLogCollection = 'iwatched_reading_log';

/// Data access for `iwatched_media_items`, `iwatched_episodes` and
/// `iwatched_reading_log` via the PocketBase REST API.
///
/// The PocketBase API rules restrict every query/write to the signed-in
/// owner, but `user_id` is a required relation field **without** an automatic
/// value, so writes inject the session's user id explicitly (and every request
/// carries the session token).
///
/// There is no realtime/stream API on purpose — callers load on demand and
/// refresh manually (`RefreshIndicator` / refresh button). PocketBase has no
/// bulk upsert / bulk update / cascade endpoints, so the equivalents are built
/// from filtered reads plus per-record POST/PATCH/DELETE requests.
class MediaRepository {
  /// The optional positional argument is only used to inject a client (with a
  /// stubbed HTTP transport in tests, or the shared instance from `main.dart`);
  /// production code falls back to a lazily created [PocketBaseClient].
  MediaRepository([this._client]);

  PocketBaseClient? _client;

  /// The PocketBase client, resolved lazily so tests can subclass without a
  /// live backend.
  PocketBaseClient get client => _client ??= PocketBaseClient();

  /// The signed-in user's id, or a [MediaRepositoryException] when signed out.
  String _requireUserId() {
    final session = client.session;
    if (session == null || session.token.isEmpty || session.userId.isEmpty) {
      throw const MediaRepositoryException('You are not signed in.');
    }
    return session.userId;
  }

  // ───────────────────────────────────────────────────────────────────────────
  // PocketBase REST helpers
  // ───────────────────────────────────────────────────────────────────────────

  /// Quotes [value] as a PocketBase filter string literal.
  String _literal(String value) {
    final escaped = value.replaceAll('\\', '\\\\').replaceAll("'", "\\'");
    return "'$escaped'";
  }

  /// Formats [value] the way PocketBase stores dates
  /// (`YYYY-MM-DD HH:MM:SS.sssZ`), so filter comparisons match the stored
  /// representation character by character.
  String _pbDateTime(DateTime value) {
    final utc = value.toUtc();
    final hour = utc.hour.toString().padLeft(2, '0');
    final minute = utc.minute.toString().padLeft(2, '0');
    final second = utc.second.toString().padLeft(2, '0');
    final millis = utc.millisecond.toString().padLeft(3, '0');
    final day = dateOnly(utc);
    return '$day $hour:$minute:$second.${millis}Z';
  }

  /// Reads **every** record of [collection] matching [filter], newest [sort]
  /// first, walking all pages (`perPage` is capped at 500 server-side).
  Future<List<Map<String, dynamic>>> _fetchRecords(
    String collection, {
    String? filter,
    String sort = '-created_at',
  }) async {
    const perPage = 500;
    final records = <Map<String, dynamic>>[];
    var page = 1;
    while (true) {
      final json = await client.send(
        'GET',
        'collections/$collection/records',
        query: <String, String>{
          'page': '$page',
          'perPage': '$perPage',
          'sort': sort,
          if (filter != null && filter.isNotEmpty) 'filter': filter,
        },
        auth: true,
      );
      final items = json['items'];
      if (items is List) {
        for (final item in items) {
          if (item is Map) records.add(item.cast<String, dynamic>());
        }
      }
      final totalPages = jsonInt(json['totalPages']) ?? 1;
      if (items is! List || items.isEmpty || page >= totalPages) break;
      page++;
    }
    return records;
  }

  /// Reads the first record of [collection] matching [filter], or `null`.
  Future<Map<String, dynamic>?> _fetchFirst(
    String collection, {
    required String filter,
    String sort = '-created_at',
  }) async {
    final json = await client.send(
      'GET',
      'collections/$collection/records',
      query: <String, String>{
        'page': '1',
        'perPage': '1',
        'sort': sort,
        'filter': filter,
      },
      auth: true,
    );
    final items = json['items'];
    if (items is List && items.isNotEmpty) {
      final first = items.first;
      if (first is Map) return first.cast<String, dynamic>();
    }
    return null;
  }

  /// Reads a single record by [id], or `null` when PocketBase answers 404.
  Future<Map<String, dynamic>?> _fetchRecordOrNull(
    String collection,
    String id,
  ) async {
    try {
      return await client.send(
        'GET',
        'collections/$collection/records/${Uri.encodeComponent(id)}',
        auth: true,
      );
    } on PocketBaseException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _postRecord(
    String collection,
    Map<String, dynamic> body,
  ) => client.send(
    'POST',
    'collections/$collection/records',
    body: body,
    auth: true,
  );

  Future<Map<String, dynamic>> _patchRecord(
    String collection,
    String id,
    Map<String, dynamic> body,
  ) => client.send(
    'PATCH',
    'collections/$collection/records/${Uri.encodeComponent(id)}',
    body: body,
    auth: true,
  );

  Future<void> _deleteRecord(String collection, String id) => client.send(
    'DELETE',
    'collections/$collection/records/${Uri.encodeComponent(id)}',
    auth: true,
  );

  /// Finds the stored episode matching the
  /// `(media_item_id, season_number, episode_number)` unique key, or `null`.
  Future<Map<String, dynamic>?> _findEpisode(
    String mediaItemId,
    int seasonNumber,
    int episodeNumber,
  ) => _fetchFirst(
    kEpisodesCollection,
    filter:
        '(media_item_id=${_literal(mediaItemId)} && '
        'season_number=$seasonNumber && '
        'episode_number=$episodeNumber)',
    sort: 'created_at',
  );

  /// Deletes the child rows of [mediaItemId] and then the item itself —
  /// PocketBase has no `ON DELETE CASCADE`, so the cascade of the old schema
  /// is reproduced explicitly.
  Future<void> _deleteItemCascade(String mediaItemId) async {
    final filter = '(media_item_id=${_literal(mediaItemId)})';
    for (final collection in const <String>[
      kEpisodesCollection,
      kReadingLogCollection,
    ]) {
      final children = await _fetchRecords(
        collection,
        filter: filter,
        sort: 'created_at',
      );
      for (final child in children) {
        final childId = child['id'];
        if (childId is String && childId.isNotEmpty) {
          await _deleteRecord(collection, childId);
        }
      }
    }
    await _deleteRecord(kMediaItemsCollection, mediaItemId);
  }

  // ───────────────────────────────────────────────────────────────────────────
  // media_items
  // ───────────────────────────────────────────────────────────────────────────

  /// Loads every media item of the signed-in user, newest first.
  Future<List<MediaItem>> fetchAll() {
    return _guard(() async {
      final records = await _fetchRecords(
        kMediaItemsCollection,
        sort: '-created_at',
      );
      return records
          .map((record) => MediaItem.fromMap(normalizeMediaItemRow(record)))
          .toList();
    }, fallback: 'Could not load your library.');
  }

  /// Loads a single item by id.
  Future<MediaItem?> fetchById(String id) {
    return _guard(() async {
      final record = await _fetchRecordOrNull(kMediaItemsCollection, id);
      return record == null
          ? null
          : MediaItem.fromMap(normalizeMediaItemRow(record));
    }, fallback: 'Could not load the item.');
  }

  /// Finds the first item that came from [externalSource] / [externalId]
  /// (e.g. `'tmdb'` / `'27205'`), or `null` when it is not tracked yet.
  ///
  /// Backs the "Already in your library" check before adding a search hit.
  Future<MediaItem?> findByExternal(String externalSource, String externalId) {
    return _guard(() async {
      final record = await _fetchFirst(
        kMediaItemsCollection,
        filter:
            '(external_source=${_literal(externalSource)} && '
            'external_id=${_literal(externalId)})',
      );
      return record == null
          ? null
          : MediaItem.fromMap(normalizeMediaItemRow(record));
    }, fallback: 'Could not check your library.');
  }

  /// Inserts [item] for the signed-in user and returns the stored row.
  Future<MediaItem> insert(MediaItem item) {
    final userId = _requireUserId();
    return _guard(() async {
      final payload = Map<String, dynamic>.from(item.toMap())
        ..['user_id'] = userId
        // Server-managed columns: PocketBase assigns `id`, `created_at` and
        // `updated_at` itself.
        ..remove('id')
        ..remove('created_at')
        ..remove('updated_at');
      final record = await _postRecord(kMediaItemsCollection, payload);
      return MediaItem.fromMap(normalizeMediaItemRow(record));
    }, fallback: 'Could not add the item.');
  }

  /// Updates an existing item (matched by [MediaItem.id]) and returns the
  /// stored row.
  Future<MediaItem> update(MediaItem item) {
    final id = item.id;
    if (id == null) {
      throw const MediaRepositoryException(
        'Cannot update an item that has no id yet.',
      );
    }
    _requireUserId();
    return _guard(() async {
      final payload = Map<String, dynamic>.from(item.toMap())
        ..remove('id')
        ..remove('user_id')
        ..remove('created_at')
        ..remove('updated_at');
      final record = await _patchRecord(kMediaItemsCollection, id, payload);
      return MediaItem.fromMap(normalizeMediaItemRow(record));
    }, fallback: 'Could not save the item.');
  }

  /// Updates **only the metadata columns** of [item] (matched by
  /// [MediaItem.id]) and returns the stored row.
  ///
  /// Used when a stored snapshot has to be refreshed in another language
  /// (TMDB): tracking state — `status`, progress, timestamps, `kind`, the
  /// external ids and `created_at` — is deliberately left untouched, and
  /// `updated_at` is maintained by PocketBase (autodate field).
  ///
  /// [item] may carry a full copy of the row (it usually does, built via
  /// [MediaItem.copyWith]); only [kMetadataUpdateFields] are sent.
  Future<MediaItem> updateMetadata(MediaItem item) {
    final id = item.id;
    if (id == null) {
      throw const MediaRepositoryException(
        'Cannot update metadata of an item that has no id yet.',
      );
    }
    _requireUserId();
    return _guard(() async {
      final record = await _patchRecord(
        kMediaItemsCollection,
        id,
        metadataUpdatePayload(item),
      );
      return MediaItem.fromMap(normalizeMediaItemRow(record));
    }, fallback: 'Could not refresh the metadata.');
  }

  /// Deletes an item together with its episodes and reading-log entries.
  Future<void> delete(String id) {
    _requireUserId();
    return _guard(() async {
      await _deleteItemCascade(id);
    }, fallback: 'Could not delete the item.');
  }

  /// Deletes **every** media item of the signed-in user (with their episodes
  /// and reading-log entries).
  ///
  /// Backs the "overwrite" import mode. PocketBase has no "delete all"
  /// endpoint, so the library is listed and every item is removed one by one.
  Future<void> deleteAll() {
    _requireUserId();
    return _guard(() async {
      final records = await _fetchRecords(
        kMediaItemsCollection,
        sort: '-created_at',
      );
      for (final record in records) {
        final id = record['id'];
        if (id is String && id.isNotEmpty) {
          await _deleteItemCascade(id);
        }
      }
    }, fallback: 'Could not delete your data.');
  }

  // ───────────────────────────────────────────────────────────────────────────
  // tracking state (Phase 3a)
  // ───────────────────────────────────────────────────────────────────────────

  /// Writes **only tracking columns** of the item with [id] and returns the
  /// stored row.
  ///
  /// [fields] must be a subset of [kTrackingUpdateFields]; anything else is
  /// rejected before a request is made, so a tracking change can never clobber
  /// the metadata snapshot (title, overview, poster, …) or the external ids.
  /// `null` values are sent on purpose — e.g. clearing `started_at` when the
  /// user resets an item to `planned` (PATCH with `null` empties the field).
  Future<MediaItem> updateTracking(String id, Map<String, dynamic> fields) {
    final unknown = fields.keys
        .where((key) => !kTrackingUpdateFields.contains(key))
        .toList();
    if (unknown.isNotEmpty) {
      return Future<MediaItem>.error(
        MediaRepositoryException(
          'Refusing to write non-tracking column(s): ${unknown.join(', ')}.',
        ),
      );
    }
    _requireUserId();
    return _guard(() async {
      final record = await _patchRecord(
        kMediaItemsCollection,
        id,
        Map<String, dynamic>.from(fields),
      );
      return MediaItem.fromMap(normalizeMediaItemRow(record));
    }, fallback: 'Could not save the change.');
  }

  /// Sets `status` (and nothing else).
  Future<MediaItem> setStatus(String id, MediaStatus status) =>
      updateTracking(id, <String, dynamic>{'status': status.wire});

  /// Sets `progress_percent` (and only that column).
  Future<MediaItem> setProgressPercent(String id, double percent) =>
      updateTracking(id, <String, dynamic>{'progress_percent': percent});

  /// Sets `progress_current` — or clears it with `null`.
  Future<MediaItem> setProgressCurrent(String id, int? current) =>
      updateTracking(id, <String, dynamic>{'progress_current': current});

  /// Sets `started_at` — or clears it with `null`.
  Future<MediaItem> setStartedAt(String id, DateTime? value) => updateTracking(
    id,
    <String, dynamic>{'started_at': value?.toUtc().toIso8601String()},
  );

  /// Sets `completed_at` — or clears it with `null`.
  Future<MediaItem> setCompletedAt(String id, DateTime? value) =>
      updateTracking(id, <String, dynamic>{
        'completed_at': value?.toUtc().toIso8601String(),
      });

  /// Sets `total_pages` — or clears it with `null`.
  Future<MediaItem> setTotalPages(String id, int? value) =>
      updateTracking(id, <String, dynamic>{'total_pages': value});

  // ───────────────────────────────────────────────────────────────────────────
  // reading log
  // ───────────────────────────────────────────────────────────────────────────

  /// Appends one entry to the user's reading log and returns the stored row.
  ///
  /// [pages] is **signed** — a positive value is reading progress, a negative
  /// value a correction. `user_id` is injected from the signed-in session (not
  /// just relying on the API rules) and `id` / `created_at` are left to the
  /// server. `logged_at` is a required field on the collection, so it defaults
  /// to "now" when [loggedAt] is omitted.
  Future<ReadingLogEntry> insertReadingLog({
    required String mediaItemId,
    required int pages,
    DateTime? loggedAt,
  }) {
    final userId = _requireUserId();
    return _guard(() async {
      final payload = <String, dynamic>{
        'user_id': userId,
        'media_item_id': mediaItemId,
        'pages': pages,
        'logged_at': isoDateTime(loggedAt ?? DateTime.now()),
      };
      final record = await _postRecord(kReadingLogCollection, payload);
      return ReadingLogEntry.fromMap(normalizeReadingLogRow(record));
    }, fallback: 'Could not save the reading log.');
  }

  /// Loads the user's reading log, oldest first.
  ///
  /// When [from] is given, only entries with `logged_at >= from` are returned.
  /// The API rules restrict the query to the signed-in owner.
  Future<List<ReadingLogEntry>> fetchReadingLog({DateTime? from}) {
    return _guard(() async {
      final records = await _fetchRecords(
        kReadingLogCollection,
        filter: from == null
            ? null
            : '(logged_at>=${_literal(_pbDateTime(from))})',
        sort: 'logged_at',
      );
      return records
          .map(
            (record) => ReadingLogEntry.fromMap(normalizeReadingLogRow(record)),
          )
          .toList();
    }, fallback: 'Could not load your reading log.');
  }

  // ───────────────────────────────────────────────────────────────────────────
  // episodes
  // ───────────────────────────────────────────────────────────────────────────

  /// Loads all episodes of [mediaItemId] ordered by season/episode.
  Future<List<Episode>> fetchEpisodes(String mediaItemId) {
    return _guard(() async {
      final records = await _fetchRecords(
        kEpisodesCollection,
        filter: '(media_item_id=${_literal(mediaItemId)})',
        sort: 'season_number,episode_number',
      );
      return records
          .map((record) => Episode.fromMap(normalizeEpisodeRow(record)))
          .toList();
    }, fallback: 'Could not load the episodes.');
  }

  /// Loads **every** episode of the signed-in user, ordered by their parent
  /// item / season / episode.
  ///
  /// Backs the JSON export, which needs the full episode list in one request.
  /// The API rules already restrict the query to the owner.
  Future<List<Episode>> fetchAllEpisodes() {
    return _guard(() async {
      final records = await _fetchRecords(
        kEpisodesCollection,
        sort: 'media_item_id,season_number,episode_number',
      );
      return records
          .map((record) => Episode.fromMap(normalizeEpisodeRow(record)))
          .toList();
    }, fallback: 'Could not load your episodes.');
  }

  /// Inserts or updates [episodes] (matched on
  /// `media_item_id, season_number, episode_number`) and returns the stored
  /// rows.
  ///
  /// The **watch state is sent along** — this is the write used when episodes
  /// are first loaded and no row exists yet. For a metadata-only refresh use
  /// [upsertEpisodeMetadata] instead.
  ///
  /// PocketBase has no upsert endpoint, so every episode is looked up by its
  /// unique key first: an existing record is PATCHed, a missing one POSTed.
  Future<List<Episode>> upsertEpisodes(List<Episode> episodes) {
    if (episodes.isEmpty) return Future<List<Episode>>.value(const <Episode>[]);
    final userId = _requireUserId();
    return _guard(() async {
      final stored = <Episode>[];
      for (final episode in episodes) {
        final existing = await _findEpisode(
          episode.mediaItemId,
          episode.seasonNumber,
          episode.episodeNumber,
        );
        final payload = Map<String, dynamic>.from(episode.toMap())
          ..remove('id')
          ..remove('user_id')
          ..remove('created_at');
        final record = existing == null
            ? await _postRecord(kEpisodesCollection, <String, dynamic>{
                ...payload,
                'user_id': userId,
              })
            : await _patchRecord(
                kEpisodesCollection,
                existing['id'] as String,
                payload,
              );
        stored.add(Episode.fromMap(normalizeEpisodeRow(record)));
      }
      return stored;
    }, fallback: 'Could not save the episodes.');
  }

  /// Upserts **only the metadata columns** of [episodes] (matched on
  /// `media_item_id, season_number, episode_number`).
  ///
  /// Used by the language-driven refresh: `watched` stays exactly as the user
  /// left it (the column is simply not part of the PATCH payload, so an
  /// existing row keeps it and the collection default `false` applies to a row
  /// inserted for the first time).
  Future<List<Episode>> upsertEpisodeMetadata(List<Episode> episodes) {
    if (episodes.isEmpty) return Future<List<Episode>>.value(const <Episode>[]);
    final userId = _requireUserId();
    return _guard(() async {
      final stored = <Episode>[];
      for (final episode in episodes) {
        final existing = await _findEpisode(
          episode.mediaItemId,
          episode.seasonNumber,
          episode.episodeNumber,
        );
        final payload = episodeMetadataPayload(episode);
        final record = existing == null
            ? await _postRecord(kEpisodesCollection, <String, dynamic>{
                ...payload,
                'user_id': userId,
              })
            : await _patchRecord(
                kEpisodesCollection,
                existing['id'] as String,
                payload,
              );
        stored.add(Episode.fromMap(normalizeEpisodeRow(record)));
      }
      return stored;
    }, fallback: 'Could not save the episodes.');
  }

  /// Marks a single episode as watched / unwatched and returns the stored row.
  ///
  /// [watchedAt] is cleared explicitly when un-watching.
  Future<Episode> setWatched(String episodeId, bool watched) {
    _requireUserId();
    return _guard(() async {
      final record = await _patchRecord(kEpisodesCollection, episodeId, {
        'watched': watched,
        'watched_at': watched ? DateTime.now().toUtc().toIso8601String() : null,
      });
      return Episode.fromMap(normalizeEpisodeRow(record));
    }, fallback: 'Could not update the episode.');
  }

  /// Marks **every episode of a season** of [mediaItemId] as watched and
  /// returns the updated rows.
  Future<List<Episode>> markSeasonWatched(
    String mediaItemId,
    int seasonNumber,
  ) => _updateSeasonWatchState(mediaItemId, seasonNumber, watched: true);

  /// Clears the watched state of **every episode of a season** and returns the
  /// updated rows.
  Future<List<Episode>> resetSeason(String mediaItemId, int seasonNumber) =>
      _updateSeasonWatchState(mediaItemId, seasonNumber, watched: false);

  Future<List<Episode>> _updateSeasonWatchState(
    String mediaItemId,
    int seasonNumber, {
    required bool watched,
  }) {
    _requireUserId();
    return _guard(() async {
      // PocketBase has no bulk update: the season is listed and each episode
      // is patched individually.
      final records = await _fetchRecords(
        kEpisodesCollection,
        filter:
            '(media_item_id=${_literal(mediaItemId)} && '
            'season_number=$seasonNumber)',
        sort: 'season_number,episode_number',
      );
      final watchedAt = watched
          ? DateTime.now().toUtc().toIso8601String()
          : null;
      final updated = <Episode>[];
      for (final record in records) {
        final id = record['id'];
        if (id is! String || id.isEmpty) continue;
        final patched = await _patchRecord(kEpisodesCollection, id, {
          'watched': watched,
          'watched_at': watchedAt,
        });
        updated.add(Episode.fromMap(normalizeEpisodeRow(patched)));
      }
      return updated;
    }, fallback: 'Could not update the season.');
  }

  /// Deletes a single episode.
  Future<void> deleteEpisode(String episodeId) {
    _requireUserId();
    return _guard(() async {
      await _deleteRecord(kEpisodesCollection, episodeId);
    }, fallback: 'Could not delete the episode.');
  }

  // ───────────────────────────────────────────────────────────────────────────
  // error handling
  // ───────────────────────────────────────────────────────────────────────────

  Future<T> _guard<T>(
    Future<T> Function() action, {
    required String fallback,
  }) async {
    try {
      return await action();
    } on MediaRepositoryException {
      rethrow;
    } on PocketBaseException catch (error) {
      throw MediaRepositoryException(
        describePocketBaseError(error, fallback: fallback),
        cause: error,
      );
    } catch (error) {
      throw MediaRepositoryException(fallback, cause: error);
    }
  }
}

/// The **only** fields a tracking write may touch.
///
/// Everything else on `iwatched_media_items` — the metadata snapshot,
/// ownership, `kind`, the external ids and `created_at`/`updated_at` — is out
/// of bounds for a tracking change (see [MediaRepository.updateTracking]);
/// `updated_at` is maintained by PocketBase.
const Set<String> kTrackingUpdateFields = <String>{
  'status',
  'progress_percent',
  'progress_current',
  'started_at',
  'completed_at',
  'total_pages',
};

/// The **only** fields a metadata refresh may touch.
///
/// Everything else on `iwatched_media_items` (tracking state, ownership, kind,
/// the external ids, timestamps) belongs to the user or the server.
const Set<String> kMetadataUpdateFields = <String>{
  'title',
  'original_title',
  'release_year',
  'overview',
  'poster_url',
  'total_seasons',
  'total_episodes',
  'runtime',
};

/// Builds the PATCH payload for [MediaRepository.updateMetadata].
///
/// Nullable columns are sent as `null` on purpose: a language in which TMDB
/// has no overview (or poster) must be able to clear a stale one (PocketBase
/// empties the field on `PATCH` with `null`). The set of keys is exactly
/// [kMetadataUpdateFields] — see the guard test.
Map<String, dynamic> metadataUpdatePayload(MediaItem item) {
  return <String, dynamic>{
    'title': item.title,
    'original_title': item.originalTitle,
    'release_year': item.releaseYear,
    'overview': item.overview,
    'poster_url': item.posterUrl,
    'total_seasons': item.totalSeasons,
    'total_episodes': item.totalEpisodes,
    'runtime': item.runtime,
  };
}

/// The **only** fields an episode metadata refresh may touch.
///
/// The watch state (`watched`, `watched_at`) and the identity columns
/// (`id`, `user_id`, `created_at`) are out of bounds — see
/// [MediaRepository.upsertEpisodeMetadata].
const Set<String> kEpisodeMetadataFields = <String>{
  'media_item_id',
  'season_number',
  'episode_number',
  'name',
  'overview',
  'air_date',
  'still_url',
  'runtime',
};

/// Builds the payload for [MediaRepository.upsertEpisodeMetadata] — exactly
/// [kEpisodeMetadataFields], never the watch state. Nullable columns are sent
/// as `null` so a language without a localized title/overview/still can clear
/// a stale one.
Map<String, dynamic> episodeMetadataPayload(Episode episode) {
  return <String, dynamic>{
    'media_item_id': episode.mediaItemId,
    'season_number': episode.seasonNumber,
    'episode_number': episode.episodeNumber,
    'name': episode.name,
    'overview': episode.overview,
    'air_date': episode.airDate == null ? null : dateOnly(episode.airDate!),
    'still_url': episode.stillUrl,
    'runtime': episode.runtime,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// PocketBase record normalization
// ─────────────────────────────────────────────────────────────────────────────

/// Nullable number fields of `iwatched_media_items`: PocketBase answers `0`
/// for an unset number, which has to become `null` again.
const Set<String> _mediaItemNullableNumbers = <String>{
  'release_year',
  'total_pages',
  'total_seasons',
  'total_episodes',
  'progress_percent',
  'progress_current',
  'runtime',
};

/// Nullable text / date fields of `iwatched_media_items`: PocketBase answers
/// `""` for an unset field.
const Set<String> _mediaItemNullableTexts = <String>{
  'original_title',
  'overview',
  'poster_url',
  'isbn',
  'external_source',
  'external_id',
  'started_at',
  'completed_at',
};

/// Nullable number fields of `iwatched_episodes` (`season_number` and
/// `episode_number` are required and never nulled).
const Set<String> _episodeNullableNumbers = <String>{'runtime'};

/// Nullable text / date fields of `iwatched_episodes`.
const Set<String> _episodeNullableTexts = <String>{
  'name',
  'overview',
  'air_date',
  'still_url',
  'watched_at',
};

/// Nullable date fields of `iwatched_reading_log` (`pages` is required and
/// never nulled).
const Set<String> _readingLogNullableTexts = <String>{'logged_at'};

Map<String, dynamic> _normalizeRow(
  Map<String, dynamic> record,
  Set<String> nullableNumbers,
  Set<String> nullableTexts,
) {
  final row = Map<String, dynamic>.from(record);
  for (final field in nullableNumbers) {
    final value = row[field];
    if (value is num && value == 0) row[field] = null;
  }
  for (final field in nullableTexts) {
    final value = row[field];
    if (value is String && value.isEmpty) row[field] = null;
  }
  return row;
}

/// Translates a PocketBase `iwatched_media_items` record into the nullable
/// shape [MediaItem.fromMap] expects.
///
/// PocketBase has no nullable storage: an unset number comes back as `0` and
/// an unset text/date field as `""`. Only the nullable fields are normalized;
/// `kind`, `status`, `title`, `user_id` and `authors` (always a list) are left
/// alone.
Map<String, dynamic> normalizeMediaItemRow(Map<String, dynamic> record) =>
    _normalizeRow(record, _mediaItemNullableNumbers, _mediaItemNullableTexts);

/// Translates a PocketBase `iwatched_episodes` record into the nullable shape
/// [Episode.fromMap] expects (see [normalizeMediaItemRow]).
Map<String, dynamic> normalizeEpisodeRow(Map<String, dynamic> record) =>
    _normalizeRow(record, _episodeNullableNumbers, _episodeNullableTexts);

/// Translates a PocketBase `iwatched_reading_log` record into the nullable
/// shape [ReadingLogEntry.fromMap] expects (see [normalizeMediaItemRow]).
Map<String, dynamic> normalizeReadingLogRow(Map<String, dynamic> record) =>
    _normalizeRow(record, const <String>{}, _readingLogNullableTexts);

/// Maps a [PocketBaseException] to a user-facing message.
///
/// The raw PocketBase message is appended where it adds signal — it never
/// contains secrets.
String describePocketBaseError(
  PocketBaseException error, {
  required String fallback,
}) {
  if (error.statusCode == 401 || error.statusCode == 403) {
    return 'You do not have access to this data. Try signing in again.';
  }
  final message = error.message.toLowerCase();
  if (error.statusCode == 404 && !message.contains('collection')) {
    return 'The related item no longer exists.';
  }
  final uniqueViolation = error.data.values.any(
    (entry) => entry is Map && entry['code'] == 'validation_not_unique',
  );
  if (uniqueViolation) {
    return 'This item is already in your library.';
  }
  return '$fallback (${error.message})';
}
