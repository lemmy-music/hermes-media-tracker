import 'dart:async';

// ignore: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;

/// Message handed to the browser's confirmation prompt. Browsers ignore the
/// custom text for `beforeunload`, but returning a value is what triggers the
/// prompt at all.
const String kUnloadGuardMessage = 'Import läuft – Tab nicht schließen.';

StreamSubscription<html.Event>? _subscription;

/// Registers the `beforeunload` listener: closing or reloading the tab while
/// enabled asks the browser for confirmation. Calling it twice is harmless.
void enableUnloadGuard() {
  _subscription ??= html.window.onBeforeUnload.listen((event) {
    event.preventDefault();
    if (event is html.BeforeUnloadEvent) {
      event.returnValue = kUnloadGuardMessage;
    }
  });
}

/// Removes the `beforeunload` listener again, so leaving the page works
/// without confirmation once the export/import has finished.
void disableUnloadGuard() {
  _subscription?.cancel();
  _subscription = null;
}
