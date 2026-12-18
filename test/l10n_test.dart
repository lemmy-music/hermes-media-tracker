import 'package:flutter_test/flutter_test.dart';
import 'package:media_tracker/l10n/app_language.dart';
import 'package:media_tracker/l10n/app_strings.dart';
import 'package:media_tracker/models/media_item.dart';
import 'package:media_tracker/models/tmdb_result.dart';
import 'package:media_tracker/services/library_filter.dart';
import 'package:media_tracker/services/stats_calculator.dart';
import 'package:media_tracker/services/tmdb_client.dart';

void main() {
  group('AppStrings (German)', () {
    const de = AppStrings(AppLanguage.de);

    test('covers the headline UI terms', () {
      expect(de.library, 'Bibliothek');
      expect(de.search, 'Suche');
      expect(de.stats, 'Statistik');
      expect(de.settings, 'Einstellungen');
      expect(de.addToWatchlist, 'Zur Watchlist');
      expect(de.addAsWatched, 'Schon gesehen');
      expect(de.alreadyInLibrary, 'Bereits in deiner Bibliothek');
      expect(de.libraryEmptyTitle, 'Deine Bibliothek ist leer');
      expect(de.sendCode, 'Code senden');
      expect(de.checkInbox, 'Prüfe dein Postfach');
    });

    test('localizes enums', () {
      expect(de.kindLabel(MediaKind.movie), 'Film');
      expect(de.kindLabel(MediaKind.series), 'Serie');
      expect(de.kindLabel(MediaKind.book), 'Buch');
      expect(de.statusLabel(MediaStatus.planned), 'Geplant');
      expect(de.statusLabel(MediaStatus.inProgress), 'Angefangen');
      expect(de.statusLabel(MediaStatus.dropped), 'Abgebrochen');
      expect(de.typeLabel(TmdbMediaType.tv), 'Serie');
      expect(de.scopeLabel(TmdbSearchScope.all), 'Alle');
      expect(de.scopeLabel(TmdbSearchScope.movie), 'Filme');
      expect(de.scopeLabel(TmdbSearchScope.tv), 'Serien');
      expect(de.scopeLabel(TmdbSearchScope.books), 'Bücher');
    });
  });

  group('AppStrings (English)', () {
    const en = AppStrings(AppLanguage.en);

    test('keeps the original copy', () {
      expect(en.library, 'Library');
      expect(en.addToWatchlist, 'Add to watchlist');
      expect(en.addAsWatched, 'Mark as watched');
      expect(en.alreadyInLibrary, 'Already in your library');
      expect(en.sendCode, 'Send code');
    });

    test('plural helpers agree with their count', () {
      expect(en.seasons(1), '1 season');
      expect(en.seasons(3), '3 seasons');
      expect(en.episodes(1), '1 episode');
      expect(en.episodes(2), '2 episodes');
      expect(en.pages(1), '1 page');
      expect(en.pages(2), '2 pages');
    });

    test('localizes the book scope and author line', () {
      expect(en.scopeLabel(TmdbSearchScope.books), 'Books');
      expect(en.byAuthors('J.R.R. Tolkien'), 'by J.R.R. Tolkien');
    });
  });

  test('German plural helpers', () {
    const de = AppStrings(AppLanguage.de);
    expect(de.seasons(1), '1 Staffel');
    expect(de.seasons(3), '3 Staffeln');
    expect(de.episodes(1), '1 Folge');
    expect(de.episodes(5), '5 Folgen');
    expect(de.pages(1), '1 Seite');
    expect(de.pages(5), '5 Seiten');
  });

  test('book strings are available in both languages', () {
    const de = AppStrings(AppLanguage.de);
    const en = AppStrings(AppLanguage.en);

    expect(de.bookNoDescription, isNot('bookNoDescription'));
    expect(en.bookNoDescription, 'No description available.');
    expect(de.byAuthors('Tolkien'), 'von Tolkien');

    // The OpenLibrary service messages must not fall back to the raw key.
    for (final message in <String>[
      de.openLibraryTimeout,
      de.openLibraryUnreachable,
      de.openLibraryNotFound,
      de.openLibraryRequestFailed,
      de.openLibraryUnexpectedResponse,
      de.openLibraryUnreadableResponse,
      en.openLibraryTimeout,
      en.openLibraryUnreachable,
      en.openLibraryNotFound,
      en.openLibraryRequestFailed,
      en.openLibraryUnexpectedResponse,
      en.openLibraryUnreadableResponse,
    ]) {
      expect(message, contains('OpenLibrary'));
    }
  });

  test('ISBN search strings are available in both languages', () {
    const de = AppStrings(AppLanguage.de);
    const en = AppStrings(AppLanguage.en);

    final pairs = <(String, String)>[
      (de.searchIsbnHint, en.searchIsbnHint),
      (de.isbnLookupLabel, en.isbnLookupLabel),
      (de.isbnNotFoundTitle, en.isbnNotFoundTitle),
      (
        de.isbnNotFoundMessage('9780306406157'),
        en.isbnNotFoundMessage('9780306406157'),
      ),
    ];
    for (final (german, english) in pairs) {
      expect(german.trim(), isNotEmpty);
      expect(english.trim(), isNotEmpty);
      expect(german, isNot(english));
    }
    // The not-found message carries the ISBN it was looking for.
    expect(de.isbnNotFoundMessage('9780306406157'), contains('9780306406157'));
    expect(en.isbnNotFoundMessage('9780306406157'), contains('9780306406157'));
  });

  test(
    'search-result badge and already-watched strings exist in both languages',
    () {
      const de = AppStrings(AppLanguage.de);
      const en = AppStrings(AppLanguage.en);

      expect(de.badgeInLibrary, 'In der Bibliothek');
      expect(de.badgeWatched, 'Gesehen');
      expect(en.badgeInLibrary, 'In library');
      expect(en.badgeWatched, 'Watched');
      expect(de.alreadyWatched, 'Bereits gesehen');
      expect(en.alreadyWatched, 'Already watched');

      // None of them fall back to the raw key.
      for (final value in <String>[
        de.badgeInLibrary,
        de.badgeWatched,
        de.alreadyWatched,
        en.badgeInLibrary,
        en.badgeWatched,
        en.alreadyWatched,
      ]) {
        expect(value.trim(), isNotEmpty);
      }
      expect(de.badgeInLibrary, isNot(en.badgeInLibrary));
    },
  );

  test('parameterized strings inject the value', () {
    expect(
      AppStrings(AppLanguage.en).sentCodeTo('me@example.com'),
      contains('me@example.com'),
    );
    expect(
      AppStrings(AppLanguage.de).sentCodeTo('me@example.com'),
      contains('me@example.com'),
    );
  });

  test('TMDB language codes map onto the matching strings', () {
    expect(AppStrings.forTmdb('de-DE').language, AppLanguage.de);
    expect(AppStrings.forTmdb('en-US').language, AppLanguage.en);
    expect(AppStrings.forTmdb('de-DE').tmdbTimeout, contains('TMDB'));
  });

  group('tracking strings (phase 3a)', () {
    test('German covers the whole tracking UI', () {
      const de = AppStrings(AppLanguage.de);
      expect(de.trackingSection, 'Verfolgung');
      expect(de.progress, 'Fortschritt');
      expect(de.currentPage, 'Aktuelle Seite');
      expect(de.totalPages, 'Seiten gesamt');
      expect(de.startedAt, 'Begonnen am');
      expect(de.completedAt, 'Abgeschlossen am');
      expect(de.notSet, 'Noch nicht gesetzt');
      expect(de.deleteItem, 'Eintrag löschen');
      expect(de.seasonLabel, 'Staffel');
      expect(de.episodesLabel, 'Folgen');
      expect(de.episodeNumber(3), 'Folge 3');
      expect(de.markSeasonWatched, 'Staffel als gesehen markieren');
      expect(de.resetSeason, 'Staffel zurücksetzen');
      expect(de.noEpisodes, 'Keine Folgen gefunden');
      expect(de.airedOn, 'Ausgestrahlt am');
      expect(de.pageOf(42, 300), 'Seite 42 von 300');
      expect(de.pageOfUnknownTotal(7), 'Seite 7');
      expect(de.percentValue(42), '42 %');
      expect(de.deleteConfirmMessage('Dune'), contains('Dune'));
    });

    test('English covers the whole tracking UI', () {
      const en = AppStrings(AppLanguage.en);
      expect(en.trackingSection, 'Tracking');
      expect(en.progress, 'Progress');
      expect(en.currentPage, 'Current page');
      expect(en.totalPages, 'Total pages');
      expect(en.startedAt, 'Started on');
      expect(en.completedAt, 'Completed on');
      expect(en.notSet, 'Not set yet');
      expect(en.deleteItem, 'Delete item');
      expect(en.seasonLabel, 'Season');
      expect(en.episodesLabel, 'Episodes');
      expect(en.episodeNumber(3), 'Episode 3');
      expect(en.markSeasonWatched, 'Mark season as watched');
      expect(en.resetSeason, 'Reset season');
      expect(en.noEpisodes, 'No episodes found');
      expect(en.airedOn, 'Aired on');
      expect(en.pageOf(42, 300), 'Page 42 of 300');
      expect(en.percentValue(42), '42%');
      expect(en.deleteConfirmMessage('Dune'), contains('Dune'));
    });

    test('every new string is present in both languages', () {
      const de = AppStrings(AppLanguage.de);
      const en = AppStrings(AppLanguage.en);
      // A missing key would fall back to the raw key — catch that with a list
      // of the strings whose value must differ between the two languages.
      final pairs = <(String, String)>[
        (de.trackingSection, en.trackingSection),
        (de.progress, en.progress),
        (de.currentPage, en.currentPage),
        (de.totalPages, en.totalPages),
        (de.startedAt, en.startedAt),
        (de.completedAt, en.completedAt),
        (de.notSet, en.notSet),
        (de.pickDate, en.pickDate),
        (de.clearDate, en.clearDate),
        (de.deleteItem, en.deleteItem),
        (de.deleteConfirmTitle, en.deleteConfirmTitle),
        (de.delete, en.delete),
        (de.cancel, en.cancel),
        (de.itemDeleted, en.itemDeleted),
        (de.trackingSaveError, en.trackingSaveError),
        (de.invalidPage, en.invalidPage),
        (de.savePage, en.savePage),
        (de.noDescription, en.noDescription),
        (de.seasonLabel, en.seasonLabel),
        (de.episodesLabel, en.episodesLabel),
        (de.watchedLabel, en.watchedLabel),
        (de.markSeasonWatched, en.markSeasonWatched),
        (de.resetSeason, en.resetSeason),
        (de.noEpisodes, en.noEpisodes),
        (de.airedOn, en.airedOn),
        (de.runtimeLabel, en.runtimeLabel),
        (de.resetSeasonConfirmTitle, en.resetSeasonConfirmTitle),
        (de.episodesLoadErrorTitle, en.episodesLoadErrorTitle),
      ];
      for (final (german, english) in pairs) {
        expect(german.trim(), isNotEmpty);
        expect(english.trim(), isNotEmpty);
        expect(german, isNot(english));
      }
    });
  });

  group('stats strings (phase 5)', () {
    test('every new stats string exists in both languages', () {
      const de = AppStrings(AppLanguage.de);
      const en = AppStrings(AppLanguage.en);
      final pairs = <(String, String)>[
        (de.statsOverview, en.statsOverview),
        (de.statsStatusDistribution, en.statsStatusDistribution),
        (de.statsCompletionRate, en.statsCompletionRate),
        (de.statsEmptyTitle, en.statsEmptyTitle),
        (de.statsEmptyMessage, en.statsEmptyMessage),
        (de.statsLoadErrorTitle, en.statsLoadErrorTitle),
        (de.statsOverTime, en.statsOverTime),
        (de.statsWatchTime, en.statsWatchTime),
        (de.statsWatchTimeNoData, en.statsWatchTimeNoData),
        (de.statsPages, en.statsPages),
        (de.range1Month, en.range1Month),
        (de.range6Months, en.range6Months),
        (de.range12Months, en.range12Months),
        (de.rangeAll, en.rangeAll),
        (de.hoursShort, en.hoursShort),
        (de.minutesShort, en.minutesShort),
        (de.statsNoCompletions, en.statsNoCompletions),
      ];
      for (final (german, english) in pairs) {
        expect(german.trim(), isNotEmpty);
        expect(english.trim(), isNotEmpty);
        expect(german, isNot(english));
      }
    });

    test('range labels and month abbreviations are localized', () {
      const de = AppStrings(AppLanguage.de);
      const en = AppStrings(AppLanguage.en);

      expect(de.rangeLabel(StatsRange.all), 'Gesamt');
      expect(en.rangeLabel(StatsRange.all), 'All time');
      expect(de.rangeLabel(StatsRange.month), '1 Monat');
      expect(en.rangeLabel(StatsRange.sixMonths), '6 months');

      expect(de.monthShort(1), 'Jan');
      expect(de.monthShort(3), 'Mär');
      expect(en.monthShort(3), 'Mar');
    });

    test('thousands and watch-time formatting', () {
      const de = AppStrings(AppLanguage.de);
      const en = AppStrings(AppLanguage.en);

      expect(de.number(1234), '1.234');
      expect(en.number(1234), '1,234');
      expect(de.number(999), '999');
      expect(en.number(1234567), '1,234,567');

      expect(de.watchTime(0), '0 Min.');
      expect(de.watchTime(15), '15 Min.');
      expect(de.watchTime(42 * 60), '42 Std.');
      expect(de.watchTime(42 * 60 + 15), '42 Std. 15 Min.');
      expect(en.watchTime(42 * 60 + 15), '42 h 15 min');
      expect(de.pagesCount(1234), '1.234 Seiten');
      expect(en.pagesCount(1234), '1,234 pages');
    });
  });

  group('library search / filter / sort strings (phase 5b)', () {
    const de = AppStrings(AppLanguage.de);
    const en = AppStrings(AppLanguage.en);

    test('every new string exists in both languages', () {
      final pairs = <(String, String)>[
        (de.librarySearchHint, en.librarySearchHint),
        (de.filterLabel, en.filterLabel),
        (de.sortBy, en.sortBy),
        (de.sortRecentlyAdded, en.sortRecentlyAdded),
        (de.sortTitle, en.sortTitle),
        (de.sortReleaseYear, en.sortReleaseYear),
        (de.sortProgress, en.sortProgress),
        (de.libraryNoMatchesTitle, en.libraryNoMatchesTitle),
        (de.libraryNoMatchesMessage, en.libraryNoMatchesMessage),
        (de.resetFilters, en.resetFilters),
        (de.libraryResultCount(12, 48), en.libraryResultCount(12, 48)),
      ];
      for (final (german, english) in pairs) {
        expect(german.trim(), isNotEmpty);
        expect(english.trim(), isNotEmpty);
        expect(german, isNot(english));
      }
    });

    test('sort labels are localized', () {
      expect(de.sortLabel(LibrarySort.recentlyAdded), 'Kürzlich hinzugefügt');
      expect(de.sortLabel(LibrarySort.titleAZ), 'Titel A–Z');
      expect(en.sortLabel(LibrarySort.titleAZ), 'Title A–Z');
      expect(de.sortLabel(LibrarySort.releaseYear), 'Erscheinungsjahr');
      expect(en.sortLabel(LibrarySort.progress), 'Progress');
    });

    test('the result counter is singular-aware', () {
      expect(de.libraryResultCount(1, 48), '1 Treffer von 48');
      expect(de.libraryResultCount(12, 48), '12 Treffer von 48');
      expect(en.libraryResultCount(1, 48), '1 result of 48');
      expect(en.libraryResultCount(12, 48), '12 results of 48');
    });

    test('filter chip labels reuse the kind / status strings', () {
      expect(de.libraryKindFilterLabel(LibraryKindFilter.all), 'Alle');
      expect(en.libraryKindFilterLabel(LibraryKindFilter.all), 'All');
      expect(de.libraryKindFilterLabel(LibraryKindFilter.books), 'Bücher');
      expect(en.libraryKindFilterLabel(LibraryKindFilter.movies), 'Movies');
      expect(
        de.libraryStatusFilterLabel(LibraryStatusFilter.inProgress),
        'Angefangen',
      );
      expect(
        en.libraryStatusFilterLabel(LibraryStatusFilter.completed),
        'Completed',
      );
    });
  });

  group('bulk catch-up / add-as-watched strings', () {
    const de = AppStrings(AppLanguage.de);
    const en = AppStrings(AppLanguage.en);

    test('both actions are localized and distinguishable', () {
      expect(de.addToWatchlist, 'Zur Watchlist');
      expect(de.addAsWatched, 'Schon gesehen');
      expect(en.addToWatchlist, 'Add to watchlist');
      expect(en.addAsWatched, 'Mark as watched');
      expect(de.addToWatchlist, isNot(de.addAsWatched));
      expect(en.addToWatchlist, isNot(en.addAsWatched));
    });

    test('the open action is localized', () {
      expect(de.openInLibrary, 'In Bibliothek öffnen');
      expect(en.openInLibrary, 'Open in library');
    });

    test('the catch-up dialogs are plural-aware in both languages', () {
      expect(de.catchUpEpisodesMessage(1), contains('1 Folge'));
      expect(de.catchUpEpisodesMessage(3), contains('3 Folgen'));
      expect(en.catchUpEpisodesMessage(1), contains('1 episode'));
      expect(en.catchUpEpisodesMessage(3), contains('3 episodes'));
      expect(de.catchUpSeasonsMessage(2), contains('2 Staffeln'));
      expect(en.catchUpSeasonsMessage(2), contains('2 seasons'));

      final pairs = <(String, String)>[
        (de.catchUpEpisodesTitle, en.catchUpEpisodesTitle),
        (de.catchUpSeasonsTitle, en.catchUpSeasonsTitle),
        (de.catchUpConfirmAll, en.catchUpConfirmAll),
        (de.catchUpOnlyThis, en.catchUpOnlyThis),
        (de.catchUpOnlyThisSeason, en.catchUpOnlyThisSeason),
        (de.addAsWatchedDone, en.addAsWatchedDone),
        (de.addAsWatchedEpisodesError, en.addAsWatchedEpisodesError),
        (de.addedToWatchlist, en.addedToWatchlist),
      ];
      for (final (german, english) in pairs) {
        expect(german.trim(), isNotEmpty);
        expect(english.trim(), isNotEmpty);
        expect(german, isNot(english));
      }
    });
  });

  group('library landing tile strings (phase 9)', () {
    const de = AppStrings(AppLanguage.de);
    const en = AppStrings(AppLanguage.en);

    test('every new string exists in both languages', () {
      final pairs = <(String, String)>[
        (de.libraryTilesSubtitle, en.libraryTilesSubtitle),
        (
          de.libraryTileLabel(LibraryKindFilter.movies),
          en.libraryTileLabel(LibraryKindFilter.movies),
        ),
        (
          de.libraryTileLabel(LibraryKindFilter.all),
          en.libraryTileLabel(LibraryKindFilter.all),
        ),
        (
          de.libraryTileCount(LibraryKindFilter.all, 2),
          en.libraryTileCount(LibraryKindFilter.all, 2),
        ),
        (
          de.libraryListTitle(LibraryKindFilter.movies),
          en.libraryListTitle(LibraryKindFilter.movies),
        ),
      ];
      for (final (german, english) in pairs) {
        expect(german.trim(), isNotEmpty);
        expect(english.trim(), isNotEmpty);
        expect(german, isNot(english));
      }
    });

    test('tile counts are singular/plural-aware', () {
      expect(de.libraryTileCount(LibraryKindFilter.movies, 1), '1 Film');
      expect(de.libraryTileCount(LibraryKindFilter.movies, 128), '128 Filme');
      expect(de.libraryTileCount(LibraryKindFilter.series, 2), '2 Serien');
      expect(de.libraryTileCount(LibraryKindFilter.books, 1), '1 Buch');
      expect(de.libraryTileCount(LibraryKindFilter.books, 5), '5 Bücher');
      expect(de.libraryTileCount(LibraryKindFilter.all, 1), '1 Eintrag');
      expect(de.libraryTileCount(LibraryKindFilter.all, 5), '5 Einträge');

      expect(en.libraryTileCount(LibraryKindFilter.movies, 1), '1 movie');
      expect(en.libraryTileCount(LibraryKindFilter.movies, 128), '128 movies');
      expect(en.libraryTileCount(LibraryKindFilter.books, 2), '2 books');
      expect(en.libraryTileCount(LibraryKindFilter.all, 3), '3 items');
    });

    test('tile labels and list titles reuse the kind strings', () {
      expect(de.libraryTileLabel(LibraryKindFilter.all), 'Alle');
      expect(de.libraryTileLabel(LibraryKindFilter.books), 'Bücher');
      expect(en.libraryTileLabel(LibraryKindFilter.movies), 'Movies');

      expect(de.libraryListTitle(LibraryKindFilter.movies), 'Filme');
      expect(de.libraryListTitle(LibraryKindFilter.all), 'Bibliothek');
      expect(en.libraryListTitle(LibraryKindFilter.all), 'Library');
      expect(en.libraryListTitle(LibraryKindFilter.series), 'Series');
    });
  });

  group('login code (OTP) strings', () {
    const de = AppStrings(AppLanguage.de);
    const en = AppStrings(AppLanguage.en);

    test('every new string exists in both languages', () {
      final pairs = <(String, String)>[
        (de.sendCode, en.sendCode),
        (de.codeLoginDetails, en.codeLoginDetails),
        (de.codeExpiryNote, en.codeExpiryNote),
        (de.codeLabel, en.codeLabel),
        (de.codeHint, en.codeHint),
        (de.codeInputHint, en.codeInputHint),
        (de.signIn, en.signIn),
        (de.checkingCode, en.checkingCode),
        (de.resendEmail, en.resendEmail),
        (de.resendInSeconds(30), en.resendInSeconds(30)),
        (de.useDifferentEmail, en.useDifferentEmail),
        (de.authCodeInvalid, en.authCodeInvalid),
        (de.authCodeExpired, en.authCodeExpired),
        (de.authInputInvalid, en.authInputInvalid),
        (de.authRateLimited, en.authRateLimited),
        (de.authNetworkError, en.authNetworkError),
        (de.authGenericError, en.authGenericError),
        (de.signedInWithEmail, en.signedInWithEmail),
      ];
      for (final (german, english) in pairs) {
        expect(german.trim(), isNotEmpty);
        expect(english.trim(), isNotEmpty);
        expect(german, isNot(english));
      }
    });

    test('the resend countdown injects the seconds', () {
      expect(de.resendInSeconds(30), contains('30'));
      expect(en.resendInSeconds(30), contains('30'));
    });

    test('the code hint explains the automatic account creation', () {
      expect(de.codeLoginDetails, contains('Konto'));
      expect(de.codeLoginDetails, contains('automatisch'));
      expect(en.codeLoginDetails, contains('account'));
      expect(en.codeLoginDetails, contains('automatically'));
    });
  });

  group('export/import hardening strings', () {
    const de = AppStrings(AppLanguage.de);
    const en = AppStrings(AppLanguage.en);

    test('the export warning exists in both languages and names the count', () {
      expect(de.exportWarningTitle, 'Hinweis zum Export');
      expect(en.exportWarningTitle, 'Export note');
      expect(de.exportWarningMessage(3), contains('3 Serien'));
      expect(en.exportWarningMessage(3), contains('3 series'));
      expect(de.exportWarningMessage(3), isNot(en.exportWarningMessage(3)));
    });

    test('the import summary includes the episode count', () {
      expect(
        de.importSummary(1, 2, 30, 4),
        '1 hinzugefügt, 2 übersprungen, 30 Folgen, 4 Fehler',
      );
      expect(
        en.importSummary(1, 2, 30, 4),
        '1 added, 2 skipped, 30 episodes, 4 errors',
      );
    });
  });
}
