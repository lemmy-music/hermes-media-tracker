/// Compile-time configuration for the app.
///
/// All values below are **public by design** — they ship inside the compiled
/// web bundle. The Supabase *publishable* key only grants what Row Level
/// Security explicitly allows (here: nothing, until the user is signed in).
/// **Never** put an `sb_secret_...` / service-role key here.
///
/// Override at build time, e.g. for a staging backend:
/// ```
/// flutter build web \
///   --dart-define=POCKETBASE_URL=https://pb.example.com
/// ```
class AppConfig {
  const AppConfig._();

  /// PocketBase backend URL (auth in Phase A, data in Phase B).
  ///
  /// Override at build time with `--dart-define=POCKETBASE_URL=...` (e.g. the
  /// LAN address `http://192.168.2.10:8090`).
  static const String pocketbaseUrl = String.fromEnvironment(
    'POCKETBASE_URL',
    defaultValue: 'https://backend.lemmy.homes',
  );

  /// Supabase project URL.
  ///
  /// Still needed while the data layer (`MediaRepository`) runs on Supabase —
  /// removed once the migration to PocketBase is complete (Phase B). Use
  /// `--dart-define=SUPABASE_URL=...` to point at a staging project.
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://vqpkejsxfvaovhdomllw.supabase.co',
  );

  /// Supabase publishable (a.k.a. legacy "anon") key.
  ///
  /// Because the earlier auth flow ran on Supabase, it was created with the
  /// URL above. Removed together with [supabaseUrl] in Phase B.
  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_p9YcGjG1CJOxSI_YejdsaQ_xQU8E8je',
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

  /// Base URL of the TMDB v3 REST API.
  static const String tmdbApiBase = 'https://api.themoviedb.org/3';

  /// Base URL for TMDB images (append a size + `poster_path`).
  static const String tmdbImageBase = 'https://image.tmdb.org/t/p';
}
