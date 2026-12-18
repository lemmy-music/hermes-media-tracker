import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:media_tracker/l10n/app_language.dart';
import 'package:media_tracker/providers/auth_provider.dart';
import 'package:media_tracker/providers/settings_provider.dart';
import 'package:media_tracker/providers/theme_provider.dart';
import 'package:media_tracker/widgets/settings_button.dart';

// ─────────────────────────────────────────────────────────────────────────────
// fakes — no backend, no network
// ─────────────────────────────────────────────────────────────────────────────

/// Always signed in.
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

/// Pumps only the settings gear in a minimal provider tree — the sheet needs
/// the theme, settings and auth providers, nothing else.
Future<SettingsProvider> _pumpSettingsShell(
  WidgetTester tester, {
  AppLanguage language = AppLanguage.de,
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
        home: Scaffold(appBar: AppBar(actions: const [SettingsButton()])),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return settings;
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.settings));
  await tester.pumpAndSettle();
}

Future<void> _tapLanguage(WidgetTester tester, String label) async {
  final segment = find.text(label);
  await tester.ensureVisible(segment);
  await tester.tap(segment);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  testWidgets(
    'switching languages asks first; cancel keeps the old one, confirm applies',
    (tester) async {
      final settings = await _pumpSettingsShell(tester);
      await _openSheet(tester);

      // Tapping the other segment opens the dialog but does not switch yet.
      await _tapLanguage(tester, 'English');
      expect(find.text('Sprache wechseln?'), findsOneWidget);
      expect(find.textContaining('Metadaten-Aktualisierung'), findsOneWidget);
      expect(settings.language, AppLanguage.de);

      // Cancel: dialog closes, language unchanged.
      await tester.tap(find.widgetWithText(TextButton, 'Abbrechen'));
      await tester.pumpAndSettle();
      expect(find.text('Sprache wechseln?'), findsNothing);
      expect(settings.language, AppLanguage.de);

      // Repeat and confirm: the switch goes through.
      await _tapLanguage(tester, 'English');
      expect(find.text('Sprache wechseln?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Wechseln'));
      await tester.pumpAndSettle();
      expect(find.text('Sprache wechseln?'), findsNothing);
      expect(settings.language, AppLanguage.en);
    },
  );
}
