// Fail if SwiftPM falls back to the host or builds the unoptimized debug configuration.
#if !os(Android) || !arch(arm64) || DEBUG
#error("The Android Swift check requires an arm64 Android release build")
#endif
