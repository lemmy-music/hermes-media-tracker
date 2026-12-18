import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../config/app_config.dart';
import '../l10n/app_language.dart';
import '../l10n/app_strings.dart';
import '../models/import_error.dart';
import '../providers/auth_provider.dart';
import '../providers/library_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/theme_provider.dart';
import '../repositories/media_repository.dart';
import '../services/data_port_service.dart';
import '../services/unload_guard.dart';

/// Central settings entry point (gear icon) shown in every screen's AppBar.
///
/// Opens a modal bottom sheet with the signed-in account (sign out), the
/// Dark-Mode toggle, the language picker and the JSON export / import
/// triggers.
class SettingsButton extends StatelessWidget {
  const SettingsButton({super.key, this.dataPortService});

  /// Overridable so widget tests can drive export/import with an injected
  /// service (no browser download, no file picker).
  final DataPortService? dataPortService;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.settings),
      tooltip: context.strings.settings,
      onPressed: () => _openSettings(context),
    );
  }

  Future<void> _openSettings(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (_) => _SettingsSheet(dataPortService: dataPortService),
    );
  }
}

class _SettingsSheet extends StatelessWidget {
  const _SettingsSheet({this.dataPortService});

  /// Injected by [SettingsButton] in tests; `null` in production.
  final DataPortService? dataPortService;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final strings = context.strings;
    final themeProvider = context.watch<ThemeProvider>();
    final settingsProvider = context.watch<SettingsProvider>();
    final authProvider = context.watch<AuthProvider>();
    final isDark = themeProvider.effectivelyDark(
      MediaQuery.of(context).platformBrightness,
    );
    final email = authProvider.email;

    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                strings.settings,
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: Icon(Icons.account_circle_outlined, color: cs.primary),
              title: Text(
                email ?? strings.signedIn,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(strings.signedInWithEmail),
            ),
            const Divider(height: 1),
            SwitchListTile(
              secondary: Icon(
                isDark ? Icons.dark_mode : Icons.light_mode,
                color: cs.primary,
              ),
              title: Text(strings.darkMode),
              subtitle: Text(isDark ? strings.darkActive : strings.lightActive),
              value: isDark,
              onChanged: (value) => themeProvider.setDark(value),
            ),
            const Divider(height: 1),
            ListTile(
              leading: Icon(Icons.language, color: cs.primary),
              title: Text(strings.languageLabel),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedButton<AppLanguage>(
                segments: [
                  for (final language in AppLanguage.values)
                    ButtonSegment<AppLanguage>(
                      value: language,
                      // Native names, identical in every language.
                      label: Text(language.label),
                    ),
                ],
                selected: <AppLanguage>{settingsProvider.language},
                showSelectedIcon: false,
                onSelectionChanged: (selection) =>
                    _confirmLanguageChange(context, selection.first),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: Icon(Icons.upload_file, color: cs.primary),
              title: Text(strings.dataExport),
              subtitle: Text(strings.dataExportSubtitle),
              onTap: () => _exportData(context),
            ),
            ListTile(
              leading: Icon(Icons.download_for_offline, color: cs.primary),
              title: Text(strings.dataImport),
              subtitle: Text(strings.dataImportSubtitle),
              onTap: () => _importData(context),
            ),
            const Divider(height: 1),
            ListTile(
              leading: Icon(Icons.logout, color: cs.error),
              title: Text(strings.signOut, style: TextStyle(color: cs.error)),
              onTap: () {
                // Grab the provider before the sheet (and its context) is gone.
                final auth = context.read<AuthProvider>();
                Navigator.of(context).pop();
                auth.signOut();
              },
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
              child: Text(
                strings.tmdbAttribution,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Version ${AppConfig.appVersion}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                  fontSize: 11,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // ─── language ──────────────────────────────────────────────────────────────

  /// Asks before switching languages, because a switch re-fetches all titles
  /// and episodes from TMDB. Cancelling keeps the old language (and the
  /// segment snaps back, since [SegmentedButton.selected] stays bound to the
  /// provider value).
  Future<void> _confirmLanguageChange(
    BuildContext context,
    AppLanguage language,
  ) async {
    final settings = context.read<SettingsProvider>();
    if (language == settings.language) return;
    final strings = AppStrings.read(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(strings.languageChangeTitle),
        content: Text(strings.languageChangeMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(strings.languageChangeConfirm),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    context.read<SettingsProvider>().setLanguage(language);
  }

  // ─── export ────────────────────────────────────────────────────────────────

  Future<void> _exportData(BuildContext context) async {
    final strings = AppStrings.read(context);
    final service =
        dataPortService ??
        DataPortService(repository: context.read<MediaRepository>());
    final messenger = ScaffoldMessenger.of(context);

    _showProgress(messenger, strings.exporting);
    // Ask the browser for confirmation before the tab is closed mid-export.
    final result = await withUnloadGuard(() => service.exportData());
    messenger.hideCurrentSnackBar();

    switch (result.status) {
      case ExportStatus.success:
        messenger.showSnackBar(SnackBar(content: Text(strings.exportDone)));
        if (result.warningSeries > 0) {
          if (!context.mounted) return;
          await _showExportWarning(context, strings, result.warningSeries);
        }
      case ExportStatus.cancelled:
        messenger.showSnackBar(
          SnackBar(content: Text(strings.exportCancelled)),
        );
      case ExportStatus.failure:
        if (!context.mounted) return;
        _showErrorDialog(
          context,
          strings.exportFailedTitle,
          result.error?.toString() ?? strings.importUnknownError,
          strings.ok,
        );
    }
  }

  // ─── import ────────────────────────────────────────────────────────────────

  Future<void> _importData(BuildContext context) async {
    final strings = AppStrings.read(context);
    final service =
        dataPortService ??
        DataPortService(repository: context.read<MediaRepository>());

    // 1. Pick & parse the file.
    Map<String, dynamic>? parsed;
    try {
      parsed = await service.pickAndParseJson();
    } on ImportFormatException catch (error) {
      if (!context.mounted) return;
      _showErrorDialog(
        context,
        strings.importFailedTitle,
        strings.importErrorMessage(error.code),
        strings.ok,
      );
      return;
    } catch (error) {
      if (!context.mounted) return;
      _showErrorDialog(
        context,
        strings.importFailedTitle,
        error.toString(),
        strings.ok,
      );
      return;
    }
    if (parsed == null) return; // user cancelled
    final importData = parsed;
    if (!context.mounted) return;

    // 2. Merge or overwrite?
    final mode = await _showImportModeDialog(context, strings);
    if (mode == null) return;

    final overwrite = mode == _ImportMode.overwrite;
    if (overwrite) {
      if (!context.mounted) return;
      final confirmed = await _showOverwriteConfirm(context, strings);
      if (confirmed != true) return;
    }

    // 3. Write. The library is reloaded afterwards so the new rows show up.
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    _showProgress(
      messenger,
      '${strings.importing}\n${strings.importRunningHint}',
    );
    // A reload would abort the import (it runs in JS and cannot be resumed),
    // so the browser asks for confirmation while it is in flight.
    final result = await withUnloadGuard(
      () => service.importData(importData, overwrite: overwrite),
    );
    messenger.hideCurrentSnackBar();

    if (!result.isSuccess) {
      if (!context.mounted) return;
      _showErrorDialog(
        context,
        strings.importFailedTitle,
        result.error ?? strings.importUnknownError,
        strings.ok,
      );
      return;
    }

    if (!context.mounted) return;
    await context.read<LibraryProvider>().load();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '${strings.importSummary(result.itemsAdded, result.itemsSkipped, result.episodesAdded, result.errors)}\n'
          '${strings.importReadingLogSummary(result.readingLogAdded)}',
        ),
        duration: const Duration(seconds: 5),
      ),
    );
  }

  // ─── dialogs ───────────────────────────────────────────────────────────────

  void _showProgress(ScaffoldMessengerState messenger, String message) {
    messenger.showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(message)),
          ],
        ),
        duration: const Duration(minutes: 1),
      ),
    );
  }

  void _showErrorDialog(
    BuildContext context,
    String title,
    String message,
    String okLabel,
  ) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(
          Icons.error_outline,
          color: Theme.of(ctx).colorScheme.error,
          size: 40,
        ),
        title: Text(title),
        content: Text(message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(okLabel),
          ),
        ],
      ),
    );
  }

  /// Warns that some series were exported without episode data: the file only
  /// carries their series-level progress, not their per-episode watch state.
  Future<void> _showExportWarning(
    BuildContext context,
    AppStrings strings,
    int seriesCount,
  ) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(
          Icons.info_outline,
          color: Theme.of(ctx).colorScheme.primary,
          size: 40,
        ),
        title: Text(strings.exportWarningTitle),
        content: Text(strings.exportWarningMessage(seriesCount)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(strings.ok),
          ),
        ],
      ),
    );
  }

  Future<_ImportMode?> _showImportModeDialog(
    BuildContext context,
    AppStrings strings,
  ) {
    return showDialog<_ImportMode>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(strings.importModeTitle),
        content: Text(strings.importModeMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(strings.cancel),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, _ImportMode.merge),
            child: Text(strings.importMerge),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, _ImportMode.overwrite),
            child: Text(strings.importOverwrite),
          ),
        ],
      ),
    );
  }

  Future<bool?> _showOverwriteConfirm(
    BuildContext context,
    AppStrings strings,
  ) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(
          Icons.warning_amber_rounded,
          color: Theme.of(ctx).colorScheme.error,
          size: 40,
        ),
        title: Text(strings.importOverwriteConfirmTitle),
        content: Text(strings.importOverwriteConfirmMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(strings.importOverwriteConfirmAction),
          ),
        ],
      ),
    );
  }
}

enum _ImportMode { merge, overwrite }
