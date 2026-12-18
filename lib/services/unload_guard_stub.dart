/// Stub implementation for non-web platforms: there is no browser tab to
/// close, so both hooks are no-ops.
void enableUnloadGuard() {}

/// Releases the guard again; no-op on native platforms.
void disableUnloadGuard() {}
