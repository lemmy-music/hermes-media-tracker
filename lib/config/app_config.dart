/// Compile-time configuration for the app.
///
/// All values below are **public by design** — they ship inside the compiled
/// web bundle. The PocketBase API rules only grant what the signed-in user is
/// allowed to see; **never** put an admin / superuser credential here.
///
/// Override at build time, e.g. for a staging backend:
/// ```
/// flutter build web \
///   --dart-define=POCKETBASE_URL=https://pb.example.com
/// ```
class AppConfig {
  const AppConfig._();

  /// PocketBase backend URL (auth and data).
  ///
  /// Override at build time with `--dart-define=POCKETBASE_URL=...` (e.g. the
  /// LAN address `http://192.168.2.10:8090`).
  static const String pocketbaseUrl = String.fromEnvironment(
    'POCKETBASE_URL',
    defaultValue: 'https://backend.lemmy.homes',
  );

  /// TMDB **Read Access Token** (v4, `Authorization: Bearer …`).
  ///
  /// Deliberately has **no default**: the token is injected at build time and
  /// must never be committed. When it is empty the metadata search degrades to
  /// a readable message instead of crashing (see [hasTmdbToken]).
  ///
  /// Inject locally / in CI with:
  /// ```
  /// flutter build web --dart-define=TMDB_TOKEN=<read-access-token>
  /// ```
  static const String tmdbToken = String.fromEnvironment('TMDB_TOKEN');

  /// Whether a TMDB token was provided at build time.
  static bool get hasTmdbToken => tmdbToken.isNotEmpty;

  /// User-visible app version shown in the settings footer.
  ///
  /// The real value is injected by CI as the short commit hash (e.g.
  /// `a6c4d17`) via `--dart-define=APP_VERSION=...`; local builds show `dev`.
  /// No manual bumping needed.
  static const String appVersion = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: 'dev',
  );

  /// Base URL of the TMDB v3 REST API.
  static const String tmdbApiBase = 'https://api.themoviedb.org/3';

  /// Base URL for TMDB images (append a size + `poster_path`).
  static const String tmdbImageBase = 'https://image.tmdb.org/t/p';
}
