import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:media_tracker/l10n/app_language.dart';
import 'package:media_tracker/l10n/app_strings.dart';
import 'package:media_tracker/main.dart';
import 'package:media_tracker/models/media_item.dart';
import 'package:media_tracker/providers/auth_provider.dart';
import 'package:media_tracker/providers/settings_provider.dart';
import 'package:media_tracker/providers/theme_provider.dart';
import 'package:media_tracker/repositories/media_repository.dart';
import 'package:media_tracker/screens/library_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// In-memory auth provider — no PocketBase backend required.
class _FakeAuth extends AuthProvider {
  _FakeAuth({AuthStatus status = AuthStatus.signedIn, String? email})
    : _status = status,
      _email =
          email ?? (status == AuthStatus.signedIn ? 'me@example.com' : null);

  AuthStatus _status;
  String? _email;

  /// Returned by [requestEmailCode] instead of succeeding.
  String? nextRequestError;

  /// Returned by [verifyEmailCode] instead of signing in.
  String? nextVerifyError;

  /// Returned by [signInWithPassword] instead of signing in.
  String? nextPasswordError;

  /// Returned by [register] instead of signing in.
  String? nextRegisterError;

  int sendCount = 0;
  int signOutCount = 0;
  int verifyCount = 0;
  int passwordCount = 0;
  int registerCount = 0;

  /// Email of the most recent [requestEmailCode] call.
  String? lastRequestedEmail;

  /// Arguments of the most recent [verifyEmailCode] call.
  String? lastVerifyEmail;
  String? lastVerifyCode;

  /// Arguments of the most recent [signInWithPassword] call.
  String? lastPasswordEmail;
  String? lastPassword;

  /// Arguments of the most recent [register] call.
  String? lastRegisterEmail;
  String? lastRegisterPassword;

  @override
  AuthStatus get status => _status;

  @override
  String? get email => _email;

  @override
  Future<String?> requestEmailCode(String email) async {
    sendCount++;
    final error = nextRequestError;
    if (error != null) return error;
    // Requesting a code does NOT sign the user in — they still have to enter
    // the 6-digit code.
    lastRequestedEmail = email;
    return null;
  }

  @override
  Future<String?> verifyEmailCode({
    required String email,
    required String code,
  }) async {
    verifyCount++;
    lastVerifyEmail = email;
    lastVerifyCode = code;
    final error = nextVerifyError;
    if (error != null) return error;
    _status = AuthStatus.signedIn;
    _email = email;
    notifyListeners();
    return null;
  }

  @override
  Future<String?> signInWithPassword({
    required String email,
    required String password,
  }) async {
    passwordCount++;
    lastPasswordEmail = email;
    lastPassword = password;
    final error = nextPasswordError;
    if (error != null) return error;
    _status = AuthStatus.signedIn;
    _email = email;
    notifyListeners();
    return null;
  }

  @override
  Future<String?> register({
    required String email,
    required String password,
  }) async {
    registerCount++;
    lastRegisterEmail = email;
    lastRegisterPassword = password;
    final error = nextRegisterError;
    if (error != null) return error;
    _status = AuthStatus.signedIn;
    _email = email;
    notifyListeners();
    return null;
  }

  @override
  Future<void> signOut() async {
    signOutCount++;
    _status = AuthStatus.signedOut;
    _email = null;
    notifyListeners();
  }

  void setStatus(AuthStatus status) {
    _status = status;
    notifyListeners();
  }
}

/// Repository stub that never touches Supabase.
class _FakeRepository extends MediaRepository {
  _FakeRepository({this.items = const <MediaItem>[], this.error});

  List<MediaItem> items;

  /// When set, [fetchAll] throws a [MediaRepositoryException] with this text.
  String? error;

  int fetchCount = 0;

  @override
  Future<List<MediaItem>> fetchAll() async {
    fetchCount++;
    final error = this.error;
    if (error != null) throw MediaRepositoryException(error);
    return items;
  }
}

MediaItem _movie(String title) => MediaItem(
  id: 'id-${title.hashCode}',
  kind: MediaKind.movie,
  title: title,
  releaseYear: 2010,
);

Future<void> _pumpApp(
  WidgetTester tester, {
  required AuthProvider auth,
  MediaRepository? repository,
  SettingsProvider? settings,
}) async {
  await tester.pumpWidget(
    MediaTrackerApp(
      themeProvider: ThemeProvider(),
      // English by default so the string assertions below stay readable and
      // independent of the app default (German). See the dedicated German
      // tests further down.
      settingsProvider: settings ?? SettingsProvider(initial: AppLanguage.en),
      authProvider: auth,
      repository: repository ?? _FakeRepository(),
    ),
  );
  // Let the (immediately resolving) fake fetch settle.
  await tester.pump();
}

void main() {
  // The language toggle persists via SharedPreferences — give it a mock store.
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  testWidgets('shows a loading indicator while the session is restored', (
    WidgetTester tester,
  ) async {
    final auth = _FakeAuth(status: AuthStatus.unknown);
    await _pumpApp(tester, auth: auth);

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Send code'), findsNothing);

    auth.setStatus(AuthStatus.signedOut);
    await tester.pump();

    expect(find.text('Send code'), findsOneWidget);
  });

  testWidgets('signed out: shows the email-code login screen', (
    WidgetTester tester,
  ) async {
    await _pumpApp(tester, auth: _FakeAuth(status: AuthStatus.signedOut));

    expect(find.text('Email address'), findsOneWidget);
    expect(find.text('Send code'), findsOneWidget);
    expect(find.text('Library'), findsNothing);
  });

  testWidgets('reacts to an auth state change', (WidgetTester tester) async {
    final auth = _FakeAuth(status: AuthStatus.signedOut);
    await _pumpApp(tester, auth: auth);
    expect(find.text('Send code'), findsOneWidget);

    auth.setStatus(AuthStatus.signedIn);
    await tester.pump();
    await tester.pump(); // let the library fetch resolve

    expect(find.text('Send code'), findsNothing);
    expect(find.text('Your library is empty'), findsOneWidget);
  });

  testWidgets('login: validates the email and shows the confirmation view', (
    WidgetTester tester,
  ) async {
    final auth = _FakeAuth(status: AuthStatus.signedOut);
    await _pumpApp(tester, auth: auth);

    // Invalid address → client-side validation, nothing sent.
    await tester.enterText(
      find.byKey(const Key('login-email-field')),
      'not-an-email',
    );
    await tester.tap(find.text('Send code'));
    await tester.pump();
    expect(find.text('Please enter a valid email address.'), findsOneWidget);
    expect(auth.sendCount, 0);

    // Valid address → confirmation view.
    await tester.enterText(
      find.byKey(const Key('login-email-field')),
      'daniel@example.com',
    );
    await tester.tap(find.text('Send code'));
    await tester.pump();
    await tester.pump();

    expect(auth.sendCount, 1);
    expect(auth.lastRequestedEmail, 'daniel@example.com');
    expect(find.text('Check your inbox'), findsOneWidget);
    expect(find.textContaining('daniel@example.com'), findsOneWidget);
  });

  testWidgets('login: surfaces a provider error message', (
    WidgetTester tester,
  ) async {
    final auth = _FakeAuth(status: AuthStatus.signedOut)
      ..nextRequestError = 'Too many requests. Please wait a few minutes.';
    await _pumpApp(tester, auth: auth);

    await tester.enterText(
      find.byKey(const Key('login-email-field')),
      'daniel@example.com',
    );
    await tester.tap(find.text('Send code'));
    await tester.pump();
    await tester.pump();

    expect(
      find.text('Too many requests. Please wait a few minutes.'),
      findsOneWidget,
    );
    expect(find.text('Check your inbox'), findsNothing);
  });

  testWidgets('signed in: renders the three navigation tabs', (
    WidgetTester tester,
  ) async {
    await _pumpApp(tester, auth: _FakeAuth());

    expect(find.text('Your library is empty'), findsOneWidget);
    expect(find.text('Library'), findsWidgets);
    expect(find.text('Search'), findsOneWidget);
    expect(find.text('Stats'), findsOneWidget);
  });

  testWidgets('bottom navigation switches to the Search tab', (
    WidgetTester tester,
  ) async {
    await _pumpApp(tester, auth: _FakeAuth());

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    expect(find.text('Find something to track'), findsOneWidget);
  });

  testWidgets('library lists the loaded items', (WidgetTester tester) async {
    await _pumpApp(
      tester,
      auth: _FakeAuth(),
      repository: _FakeRepository(
        items: [_movie('Inception'), _movie('Arrival')],
      ),
    );

    // The library tab opens on the category tiles; the list is one tap away.
    expect(find.text('Your library is empty'), findsNothing);
    await tester.tap(find.byKey(LibraryScreen.allTileKey));
    await tester.pumpAndSettle();

    expect(find.text('Inception'), findsOneWidget);
    expect(find.text('Arrival'), findsOneWidget);
    expect(find.text('Your library is empty'), findsNothing);
    expect(find.text('Movie'), findsNWidgets(2));
    expect(find.text('Planned'), findsNWidgets(2));
  });

  testWidgets('library shows an error state with a working retry', (
    WidgetTester tester,
  ) async {
    final repository = _FakeRepository(error: 'Could not load your library.');
    await _pumpApp(tester, auth: _FakeAuth(), repository: repository);

    expect(find.text('Could not load your library'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    // Backend recovers → retry loads the list.
    repository
      ..error = null
      ..items = [_movie('Inception')];

    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();

    expect(repository.fetchCount, 2);
    // Backend recovered → the landing tiles appear; open the list to see them.
    await tester.tap(find.byKey(LibraryScreen.allTileKey));
    await tester.pumpAndSettle();
    expect(find.text('Inception'), findsOneWidget);
  });

  testWidgets('settings sheet shows the account and signs out', (
    WidgetTester tester,
  ) async {
    final auth = _FakeAuth(email: 'daniel@example.com');
    await _pumpApp(tester, auth: auth);

    await tester.tap(find.byIcon(Icons.settings));
    await tester.pumpAndSettle();

    expect(find.text('daniel@example.com'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);

    // The sheet grew with the language row — scroll the sign-out row into view.
    await tester.ensureVisible(find.text('Sign out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    expect(auth.signOutCount, 1);
    // AuthGate swapped back to the login screen.
    expect(find.text('Send code'), findsOneWidget);
  });

  testWidgets('defaults to German when nothing is stored', (
    WidgetTester tester,
  ) async {
    // A provider with the default initial value == first launch, no prefs.
    await _pumpApp(tester, auth: _FakeAuth(), settings: SettingsProvider());

    expect(find.text('Deine Bibliothek ist leer'), findsOneWidget);
    expect(find.text('Bibliothek'), findsWidgets);
    expect(find.text('Suche'), findsOneWidget);
    expect(find.text('Statistik'), findsOneWidget);
    expect(find.text('Your library is empty'), findsNothing);
  });

  testWidgets('German covers the login screen too', (
    WidgetTester tester,
  ) async {
    await _pumpApp(
      tester,
      auth: _FakeAuth(status: AuthStatus.signedOut),
      settings: SettingsProvider(),
    );

    expect(find.text('Code senden'), findsOneWidget);
    expect(find.text('E-Mail-Adresse'), findsOneWidget);
    expect(find.text('Send code'), findsNothing);
  });

  testWidgets('settings sheet toggles the language immediately', (
    WidgetTester tester,
  ) async {
    await _pumpApp(tester, auth: _FakeAuth());

    await tester.tap(find.byIcon(Icons.settings));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);

    // Switch to German — the whole UI (and this sheet) must update at once.
    await tester.tap(find.text('Deutsch'));
    await tester.pumpAndSettle();
    expect(find.text('Einstellungen'), findsOneWidget);
    expect(find.text('Abmelden'), findsOneWidget);
    expect(find.text('Sprache'), findsOneWidget);

    // …and back to English.
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
  });

  group('login: email code (OTP)', () {
    Future<void> sendEmail(WidgetTester tester, {String? label}) async {
      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'daniel@example.com',
      );
      await tester.tap(find.text(label ?? 'Send code'));
      await tester.pump();
      await tester.pump();
    }

    testWidgets('after sending, the code field appears focused', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await sendEmail(tester);

      expect(find.text('Check your inbox'), findsOneWidget);
      expect(find.text('Sign-in code'), findsOneWidget);

      final field = tester.widget<TextField>(
        find.byKey(const Key('login-code-field')),
      );
      expect(field.autofocus, isTrue);
      expect(field.keyboardType, TextInputType.number);
      // The resend action starts in its cooldown against accidental spam.
      expect(find.text('Resend in 30s'), findsOneWidget);
    });

    testWidgets('too-short input keeps "Sign in" disabled', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await sendEmail(tester);

      final signIn = find.byKey(const Key('login-sign-in'));
      expect(tester.widget<FilledButton>(signIn).onPressed, isNull);

      await tester.enterText(find.byKey(const Key('login-code-field')), '123');
      await tester.pump();
      expect(tester.widget<FilledButton>(signIn).onPressed, isNull);
      expect(auth.verifyCount, 0);
    });

    testWidgets('non-digits are filtered and the code is capped at 6 digits', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await sendEmail(tester);

      await tester.enterText(
        find.byKey(const Key('login-code-field')),
        '12ab3456789',
      );
      await tester.pump();

      final field = tester.widget<TextField>(
        find.byKey(const Key('login-code-field')),
      );
      expect(field.controller?.text, '123456');
    });

    testWidgets('a correct code signs the user in', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await sendEmail(tester);

      await tester.enterText(
        find.byKey(const Key('login-code-field')),
        '123456',
      );
      await tester.pump();
      await tester.ensureVisible(find.byKey(const Key('login-sign-in')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-sign-in')));
      await tester.pump();
      await tester.pump();

      expect(auth.verifyCount, 1);
      expect(auth.lastVerifyEmail, 'daniel@example.com');
      expect(auth.lastVerifyCode, '123456');
      // The AuthGate swapped to the app — the session exists in this context.
      expect(find.text('Your library is empty'), findsOneWidget);
    });

    testWidgets('a wrong code shows an inline error', (
      WidgetTester tester,
    ) async {
      const message =
          'That code is not correct. Please check the digits from the email.';
      final auth = _FakeAuth(status: AuthStatus.signedOut)
        ..nextVerifyError = message;
      await _pumpApp(tester, auth: auth);
      await sendEmail(tester);

      await tester.enterText(
        find.byKey(const Key('login-code-field')),
        '000000',
      );
      await tester.pump();
      await tester.ensureVisible(find.byKey(const Key('login-sign-in')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-sign-in')));
      await tester.pump();
      await tester.pump();

      expect(find.text(message), findsOneWidget);
      // Still on the confirmation view — no sign-in.
      expect(find.text('Check your inbox'), findsOneWidget);
      expect(find.text('Your library is empty'), findsNothing);
    });

    testWidgets('resend re-sends the email once the cooldown elapsed', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await sendEmail(tester);
      expect(auth.sendCount, 1);

      // Cooldown is active right after sending.
      expect(find.text('Resend in 30s'), findsOneWidget);

      // Let it elapse, then resend.
      await tester.pump(const Duration(seconds: 31));
      expect(find.text('Resend email'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('login-resend')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-resend')));
      await tester.pump();
      await tester.pump();
      expect(auth.sendCount, 2);
    });

    testWidgets('shows the German code-step copy', (WidgetTester tester) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth, settings: SettingsProvider());
      await sendEmail(tester, label: 'Code senden');

      expect(find.text('Anmelde-Code'), findsOneWidget);
      expect(find.text('Anmelden'), findsOneWidget);
      expect(find.text('Erneut senden in 30s'), findsOneWidget);
      expect(find.text('Sign in'), findsNothing);
    });

    testWidgets('the code step shows the expiry note and a way back', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await sendEmail(tester);

      const en = AppStrings(AppLanguage.en);
      expect(find.text(en.codeExpiryNote), findsOneWidget);
      expect(find.text(en.codeInputHint), findsOneWidget);

      await tester.ensureVisible(find.text(en.useDifferentEmail));
      await tester.pump();
      await tester.tap(find.text(en.useDifferentEmail));
      await tester.pump();

      expect(find.text('Send code'), findsOneWidget);
      expect(find.text('Check your inbox'), findsNothing);
    });
  });

  group('login: password fallback', () {
    Future<void> openPasswordMode(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('login-mode-password')));
      await tester.pump();
    }

    testWidgets('switches to the password form and back to the code form', (
      WidgetTester tester,
    ) async {
      await _pumpApp(tester, auth: _FakeAuth(status: AuthStatus.signedOut));
      expect(find.byKey(const Key('login-email-field')), findsOneWidget);

      await openPasswordMode(tester);
      expect(find.byKey(const Key('login-password-field')), findsOneWidget);
      expect(find.text('Sign in'), findsWidgets);

      await tester.tap(find.byKey(const Key('login-mode-code')));
      await tester.pump();
      expect(find.byKey(const Key('login-password-field')), findsNothing);
      expect(find.text('Send code'), findsOneWidget);
    });

    testWidgets('validates the password field before calling the provider', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await openPasswordMode(tester);

      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'daniel@example.com',
      );
      await tester.tap(find.byKey(const Key('login-password-submit')));
      await tester.pump();

      expect(find.text('Please enter your password.'), findsOneWidget);
      expect(auth.passwordCount, 0);
    });

    testWidgets('a correct password signs the user in', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await openPasswordMode(tester);

      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'daniel@example.com',
      );
      await tester.enterText(
        find.byKey(const Key('login-password-field')),
        'secret-password',
      );
      await tester.ensureVisible(
        find.byKey(const Key('login-password-submit')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-password-submit')));
      await tester.pump();
      await tester.pump();

      expect(auth.passwordCount, 1);
      expect(auth.lastPasswordEmail, 'daniel@example.com');
      expect(auth.lastPassword, 'secret-password');
      expect(find.text('Your library is empty'), findsOneWidget);
    });

    testWidgets('surfaces a wrong-credentials error inline', (
      WidgetTester tester,
    ) async {
      const message = 'Incorrect email or password.';
      final auth = _FakeAuth(status: AuthStatus.signedOut)
        ..nextPasswordError = message;
      await _pumpApp(tester, auth: auth);
      await openPasswordMode(tester);

      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'daniel@example.com',
      );
      await tester.enterText(
        find.byKey(const Key('login-password-field')),
        'wrong-password',
      );
      await tester.ensureVisible(
        find.byKey(const Key('login-password-submit')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-password-submit')));
      await tester.pump();
      await tester.pump();

      expect(find.text(message), findsOneWidget);
      expect(find.text('Your library is empty'), findsNothing);
    });
  });

  group('login: registration', () {
    Future<void> openRegisterMode(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('login-mode-register')));
      await tester.pump();
    }

    testWidgets('rejects a password shorter than 8 characters', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await openRegisterMode(tester);

      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'new@example.com',
      );
      await tester.enterText(
        find.byKey(const Key('login-password-field')),
        'short',
      );
      await tester.ensureVisible(
        find.byKey(const Key('login-register-submit')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-register-submit')));
      await tester.pump();

      expect(
        find.text('The password must be at least 8 characters long.'),
        findsOneWidget,
      );
      expect(auth.registerCount, 0);
    });

    testWidgets('creates the account and signs in', (
      WidgetTester tester,
    ) async {
      final auth = _FakeAuth(status: AuthStatus.signedOut);
      await _pumpApp(tester, auth: auth);
      await openRegisterMode(tester);

      expect(find.text('Create account'), findsWidgets);

      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'new@example.com',
      );
      await tester.enterText(
        find.byKey(const Key('login-password-field')),
        'long-enough-password',
      );
      await tester.ensureVisible(
        find.byKey(const Key('login-register-submit')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-register-submit')));
      await tester.pump();
      await tester.pump();

      expect(auth.registerCount, 1);
      expect(auth.lastRegisterEmail, 'new@example.com');
      expect(auth.lastRegisterPassword, 'long-enough-password');
      expect(find.text('Your library is empty'), findsOneWidget);
    });

    testWidgets('surfaces a provider error (email already in use)', (
      WidgetTester tester,
    ) async {
      const message =
          'An account with this email address already exists. '
          'Please sign in instead.';
      final auth = _FakeAuth(status: AuthStatus.signedOut)
        ..nextRegisterError = message;
      await _pumpApp(tester, auth: auth);
      await openRegisterMode(tester);

      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'daniel@example.com',
      );
      await tester.enterText(
        find.byKey(const Key('login-password-field')),
        'long-enough-password',
      );
      await tester.ensureVisible(
        find.byKey(const Key('login-register-submit')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-register-submit')));
      await tester.pump();
      await tester.pump();

      expect(find.text(message), findsOneWidget);
      expect(find.text('Your library is empty'), findsNothing);
    });

    testWidgets('"Back to sign in" returns to the code form', (
      WidgetTester tester,
    ) async {
      await _pumpApp(tester, auth: _FakeAuth(status: AuthStatus.signedOut));
      await openRegisterMode(tester);

      await tester.ensureVisible(find.byKey(const Key('login-mode-code')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-mode-code')));
      await tester.pump();

      expect(find.text('Send code'), findsOneWidget);
      expect(find.byKey(const Key('login-register-submit')), findsNothing);
    });

    testWidgets('shows the German registration copy', (
      WidgetTester tester,
    ) async {
      await _pumpApp(
        tester,
        auth: _FakeAuth(status: AuthStatus.signedOut),
        settings: SettingsProvider(),
      );
      await tester.tap(find.byKey(const Key('login-mode-register')));
      await tester.pump();

      expect(find.text('Konto erstellen'), findsWidgets);
      expect(find.text('Zurück zur Anmeldung'), findsOneWidget);
      expect(find.text('Create account'), findsNothing);
    });
  });
}
