/// Page-leave guard for long-running export / import runs.
///
/// The JSON import/export runs in JavaScript and cannot be resumed, so on
/// **web** a `beforeunload` listener asks the browser for confirmation before
/// the tab is closed or reloaded while the operation is in flight. On
/// **native** platforms there is no page to leave and the implementation is a
/// no-op. The conditional export keeps `dart:html` out of the mobile build
/// (same pattern as `download_helper.dart`).
library;

import 'unload_guard_stub.dart' if (dart.library.html) 'unload_guard_web.dart';

export 'unload_guard_stub.dart' if (dart.library.html) 'unload_guard_web.dart';

/// Runs [action] while the unload guard is active and always releases the
/// guard again — even when [action] throws.
///
/// [enable] / [disable] exist so tests can observe the guard without a
/// browser (and so a caller can supply its own implementation); production
/// callers use the platform implementations above.
Future<T> withUnloadGuard<T>(
  Future<T> Function() action, {
  void Function()? enable,
  void Function()? disable,
}) async {
  (enable ?? enableUnloadGuard)();
  try {
    return await action();
  } finally {
    (disable ?? disableUnloadGuard)();
  }
}
