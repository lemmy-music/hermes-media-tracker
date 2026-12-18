# iwatched

A personal tracker for **movies, series and books** — search a title, add it to your library, and keep track of what you've watched or read.

> The app is called **iwatched**. The repository (`hermes-media-tracker`) and the Dart package (`media_tracker`) keep their historical names — the GitHub Pages path is tied to the repo name and the package name is baked into every import.

[![Build & Deploy to GitHub Pages](https://github.com/lemmy-music/hermes-media-tracker/actions/workflows/build-web.yml/badge.svg)](https://github.com/lemmy-music/hermes-media-tracker/actions/workflows/build-web.yml)

**Live app:** https://lemmy-music.github.io/hermes-media-tracker/

> The web app is the current deployment and test surface. The code is kept portable towards a native Android build from the same codebase.

---

## Features

**Search & add** — search movies and series via [TMDB](https://www.themoviedb.org/) and books via [OpenLibrary](https://openlibrary.org/); covers, descriptions and metadata are pre-filled. Duplicate detection keeps the same title out of your library twice. An **ISBN** (ISBN-10 or ISBN-13, check digit validated) can be typed straight into the search field — including dashes, spaces and an `ISBN` prefix. Each result already shows its **library status**: an **"In library"** badge when you track the title and a **"Watched"** badge when it is completed (both, if it is), so you can see at a glance what you already have before tapping.

**Instant feedback** — a freshly added title shows up **immediately**, with no extra server request: it is placed straight into the in-memory library, so the list, the category-tile counts and the search "In library" badge all update the moment the add succeeds instead of waiting for the next reload. The confirmation snack bar then offers an **Open** action that jumps straight into the new entry's detail view — handy to record *where you are* — for example a series opens on the season you're currently watching. It is offered, never forced.

**Track by media type, at the right granularity:**

| Type | Tracking |
|------|----------|
| **Movie** | status (planned / in progress / completed / dropped) + progress in percent |
| **Book** | status + page-based progress (`page 120 of 400`), editable total page count, percent fallback |
| **Series** | per-**episode** check-off with season browser, bulk "mark season" / "reset season" |

Series status and progress are **derived** from the checked episodes (e.g. 10/19 → 52.6 % and "in progress"; all watched → "completed"). `dropped` is never overwritten automatically. Episode titles and descriptions are available inline (tap a row to expand).

**Timestamps** — start and completion dates are tracked automatically and can be edited or back-dated manually.

**Browse by category** — the library tab opens on four fixed category banners (**Movies / Series / Books / All**) with the entry count of each, so a large library does not bury the list on open. Each banner is a tall card (~1 column on phones, 2 from 600 px) whose background is that category's newest cover — with one or two older covers fanned behind it and a dark→transparent scrim keeping the white label/count readable; a category without any cover falls back to a calm theme gradient, never an empty card. Tapping a banner opens the list filtered to that category (the filter chip shows the preselection and stays changeable).

**Find things again** — the library is searchable (title, plus authors for books; diacritic-tolerant, so "herr" finds "Der Herr der Ringe") and filterable by media type and status, with sorting by recently added, title, release year or progress.

**Statistics** —
- *Overview:* counts per type, status distribution, completion rate per type.
- *Over time* (1 / 6 / 12 months / all time): completions per period (movies and books by completion date, series by each watched episode), **watch time** in hours (episode + movie runtimes) and **pages read**.
- Pages come from an actual **reading log** (see below), not an estimate.

**Backup** — export the whole library (items, episodes, watch state and the reading log) as versioned JSON, and import it back in *merge* or *overwrite* mode.

**Language** — German / English toggle (German is the default). Switching updates the UI, TMDB metadata and search language, and re-fetches stored metadata — including episode titles and descriptions.

**Per-user data** — passwordless sign-in: enter your e-mail, get a **6-digit code**, type it in — done. New addresses automatically become an account and are verified by that same code (no password, no confirmation link, no separate "register" step). The backend is a self-hosted [PocketBase](https://pocketbase.io/) instance; every collection enforces `user_id = @request.auth.id` via API rules, so nothing is readable or writable without an authenticated session and each app account only ever sees its own rows. The iwatched instance gets its **own auth collection** (`iwatched_users`), separate from any other app on the same PocketBase.

---

## Tech stack

| Layer | Choice |
|---|---|
| App | Flutter (Dart 3), Material 3, `provider` for state, `fl_chart` for charts |
| Backend | Self-hosted **PocketBase** (SQLite) — e-mail-code auth (6-digit OTP) + owner-only API rules, batch API |
| Metadata | TMDB (movies/series), OpenLibrary (books) |
| Hosting | GitHub Pages, deployed by GitHub Actions on every push |

---

## Architecture

### Data model

Four collections in PocketBase (see [`pb_migrations/`](pb_migrations) on the backend host; the old `supabase/` folder is kept for history only):

- **`iwatched_users`** — auth collection (e-mail only, password login deliberately disabled). Sign-in and sign-up are the same flow: request a 6-digit code, enter it, the account is verified and signed in. `authRule = verified = true` keeps unverified sign-up attempts unusable; a cron hook deletes abandoned unverified records after 24 h.
- **`iwatched_media_items`** — one record per tracked title. Holds the metadata snapshot (title, year, overview, poster, external id, runtime) *and* the tracking state (status, progress, timestamps). Books additionally use `authors`, `total_pages`, `isbn`; series use `total_seasons`, `total_episodes`.
- **`iwatched_episodes`** — per-episode watch state for series (`season_number`, `episode_number`, `watched`, `watched_at`) plus lazily cached TMDB metadata (name, overview, air date, still, runtime). Unique per `(media_item_id, season_number, episode_number)`; deleted with their parent (`cascadeDelete` on the relation).
- **`iwatched_reading_log`** — signed page deltas per book (`pages`, `logged_at`). Every commit of a book's page position writes one entry (a correction downwards logs a negative value), which is what makes "pages read per period" exact.

API rules on all three data collections restrict every list/view/update/delete to `user_id = @request.auth.id` and only allow creates carrying the caller's own `user_id` — the PocketBase equivalent of the old owner-only RLS. The app writes bulk data (episode upserts, deletes) through PocketBase's transactional **batch API** (≤100 operations per request).

### Layout

```
lib/
├── config/        app configuration (PocketBase URL, TMDB token)
├── l10n/          German/English string maps
├── models/        MediaItem, Episode, ReadingLogEntry, TMDB + OpenLibrary models
├── providers/     auth, settings, library; pure rules (tracking, series, theme)
├── repositories/  PocketBase REST CRUD (batch writes, paging, row normalisation)
├── screens/       library, search, media detail, login, stats
├── services/      PocketBase client, TMDB + OpenLibrary clients, ISBN parsing,
│                  library filter, stats calculator, export/import, download +
│                  unload guard helpers
└── widgets/       shared UI (library list view + category banners, settings sheet,
                   media tiles, detail sheets, auth gate)
```

Business rules are deliberately kept out of the widgets: page-progress deltas, series
derivation, library filtering and stats aggregation are all **pure functions** with
their own unit tests.

---

## Local development

Requires the Flutter SDK.

```bash
git clone https://github.com/lemmy-music/hermes-media-tracker.git
cd hermes-media-tracker
flutter pub get
flutter run -d chrome --dart-define=TMDB_TOKEN=YOUR_TMDB_TOKEN
```

- The **PocketBase backend URL** is a compiled-in default in `lib/config/app_config.dart` (`https://backend.lemmy.homes`); override it with `--dart-define=POCKETBASE_URL=…` (e.g. `http://192.168.2.10:8090` for local development). There is no API key in the client — PocketBase protects each collection with API rules (owner-only, authenticated) instead.
- The **TMDB token** is *not* committed. It is injected at build time through a `dart-define` (GitHub Actions passes the `TMDB_TOKEN` repository secret). Without it the app degrades gracefully: search shows a configuration hint instead of results.

### Backend

The backend is a self-hosted PocketBase instance (stack `pocketbase` on the Docker host, `pb_data` + `pb_migrations` + `pb_hooks` bind-mounted). Schema changes live as versioned migrations in `pb_migrations/` and are applied automatically on start; `pb_hooks/iwatched_cleanup.pb.js` deletes abandoned unverified accounts. SMTP (Resend) and rate limits are configured in PocketBase's settings. The legacy `supabase/` folder is kept for history only — the app no longer talks to Supabase.

### Checks

```bash
dart analyze     # must be clean
flutter test     # full suite
```

---

## Deployment

Pushing to `main` triggers [`.github/workflows/build-web.yml`](.github/workflows/build-web.yml):

1. install Flutter (stable) and dependencies
2. `dart analyze`
3. `flutter build web --release`, injecting the `TMDB_TOKEN` repository secret as a `dart-define`
4. publish `build/web` to the `gh-pages` branch, which GitHub Pages serves

---

## Roadmap

| Phase | Scope | State |
|---|---|---|
| 0 | Project setup, Pages pipeline, app shell | ✅ |
| 1a | Supabase schema, magic-link auth, data layer, library list | ✅ |
| 1b | JSON export / import | ✅ |
| 2 | TMDB + OpenLibrary clients, search & detail UI, language toggle | ✅ |
| 3a | Tracking UI for movies and books | ✅ |
| 3b | Series tracking on episode level | ✅ |
| 5a | Stats screen (overview, completions, watch time, pages) | ✅ |
| 5b | Library search, filters, sorting | ✅ |
| 5c | Reading log (exact pages per period) | ✅ |
| 6a | ISBN text search | ✅ |
| 6b | ISBN barcode scanner (camera) | ⏸️ deferred to a native build |
| 7 | Bulk catch-up prompts, add-as-watched from search | ✅ |
| 8 | Library / watched status badges in search results | ✅ |
| 9 | Category tiles landing screen for the library | ✅ |
| 10 | Season pre-selection when opening a series | ✅ |
| 11 | Instant library adoption of new items + open-from-search | ✅ |
| 12 | Premium category banners with cover artwork | ✅ |
| 13 | Email-code sign-in next to the magic link (iOS PWA fix) | ✅ |
| 14 | Sign in by **pasting the magic link** (the real iOS-PWA fix) | ✅ |
| 15 | List title follows the filter; search hits ranked by popularity | ✅ |
| 16 | JSON export/import covers the reading log too | ✅ |
| 17 | Backend moved from Supabase to a self-hosted **PocketBase** (own `iwatched_*` collections, owner-only API rules, versioned migrations) | ✅ |
| 18 | **Passwordless e-mail-code auth**: sign-up and sign-in are one flow (6-digit code verifies the account), password login removed, unverified accounts gated + auto-cleaned | ✅ |
| 19 | **Fast import**: episode lookups once per series, batch API for writes/deletes, browser unload guard while import/export runs | ✅ |

Detailed vision, decisions and known limitations: [`PROJECT.md`](PROJECT.md).

---

## Data sources

- This product uses the **TMDB API** but is not endorsed or certified by TMDB.
- Book metadata from **[OpenLibrary](https://openlibrary.org/)**.

---

## Known limitations

- **Book titles are not localized.** OpenLibrary exposes titles at *work* level (usually the original title); localized titles only exist on individual editions. A localized title would need an extra edition lookup per book.
- **Specials (season 0) are not tracked** — they would skew the derived progress. Could be added later behind a toggle.
- **An ISBN lookup stores the *work* key while showing *edition* metadata** (ISBNs identify a specific printing). This is what lets an ISBN add dedup against a normal title search; the trade-off is that two editions of the same work count as one entry.
- **Reading history** starts from the reading-log migration: the backfill covers already-completed books, but pages read in a book that was in progress at that moment were never recorded.
- **The ISBN barcode scanner is deferred** — `mobile_scanner` is a camera plugin that cannot run in the Flutter-web test loop; the web app ships the text-input path instead.
- **Login depends on e-mail delivery.** Sign-in/sign-up codes are sent through the backend's SMTP provider (Resend). If mail is unavailable, no new code can be issued — existing sessions stay valid (1-year token, refreshed on every app start). The sign-up endpoint is rate-limited per IP and unverified accounts are deleted after 24 hours.
- **A large JSON import is not resumable.** The import runs in the browser tab; it is batched (fast, ~1 s for 1,000 episodes) and guarded against accidental reload/close while running, but a deliberate hard reload aborts it — simply run "overwrite" import again.

Secrets are never committed; API tokens are injected at build time.
