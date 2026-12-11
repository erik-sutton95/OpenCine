// JNI facade for the Nikon Android integration: the Kotlin class
// `com.opencapture.opencine.nikon.NikonNative` (OpenCine Android module `:nikon`) declares
// these natives, and an app's Swift Android library that links this target exports them as
// `Java_com_opencapture_opencine_nikon_NikonNative_<name>`.
//
// Hand-written `@_cdecl` shims moved from OpenZCine's SwiftCoreJNI.swift. Coarse boundary
// rules apply: strings/byte arrays and primitives only.
//
// This file compiles empty on Darwin.
#if os(Android)

    import Foundation
    import OpenCineJNISupport
    import OpenCineNikon
    import enum OpenCineCameraVocabulary.ControlRefusal

    // MARK: - JNI plumbing

    /// Closes a Kotlin-owned raw USB transport before a Swift handle exists.
    ///
    /// `sessionConnectUsb` receives an already-claimed Android interface. If
    /// constructing its global JNI handle fails, no Swift session will reach
    /// the normal disconnect path, so release that platform resource directly
    /// instead of leaving the camera interface claimed until process exit.
    private func closeKotlinUSBTransport(
        _ env: UnsafeMutablePointer<JNIEnv?>, _ transport: jobject?
    ) {
        guard let transport else { return }
        let fns = table(env)
        guard let type = fns.GetObjectClass!(env, transport) else { return }
        defer { fns.DeleteLocalRef!(env, type) }
        guard let close = optionalInstanceMethod(env, type, "close", "()V") else { return }
        var arguments = jvalue()
        fns.CallVoidMethodA!(env, transport, close, &arguments)
    }

    // MARK: - Protocol logic

    /// `NikonNative.deriveAccessPointSSID(cameraName): String?`; real core call:
    /// PTP friendly name `ZR_6001234` → camera-AP SSID `NIKON_ZR_01234`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_deriveAccessPointSSID")
    public func swiftCoreDeriveAccessPointSSID(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, cameraName: jstring?
    ) -> jstring? {
        guard let name = swiftString(env, cameraName),
            let ssid = CameraWiFiSSID.deriveSSID(fromCameraName: name)
        else { return nil }
        return javaString(env, ssid)
    }

    /// `NikonNative.parseCameraWifiScreen(transcript): String?`; sends one
    /// ephemeral ML Kit transcript through the shared camera-screen policy.
    /// Kotlin receives only a validated `SSID<US>key` wire value, never a local
    /// reimplementation of the Nikon OCR correction rules.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_parseCameraWifiScreen")
    public func swiftCoreParseCameraWifiScreen(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, transcript: jstring?
    ) -> jstring? {
        guard let transcript = swiftString(env, transcript), !transcript.isEmpty,
            let parsed = AndroidCameraWiFiScreenParserWire.parse(transcript)
        else { return nil }
        return javaString(env, parsed)
    }

    /// `NikonNative.manualCameraWifiCredentials(ssid, key): String?`; validates
    /// credentials the operator typed off the camera screen when on-device OCR
    /// is unavailable. Same shared policy as the iOS manual-entry form, so the
    /// fallback cannot drift between shells. Never logs or stores either field.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_manualCameraWifiCredentials")
    public func swiftCoreManualCameraWifiCredentials(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, ssid: jstring?, key: jstring?
    ) -> jstring? {
        guard let ssid = swiftString(env, ssid), let key = swiftString(env, key),
            let wire = AndroidCameraWiFiScreenParserWire.manual(ssid: ssid, key: key)
        else { return nil }
        return javaString(env, wire)
    }

    /// `NikonNative.resolveDisplayName(rawName): String`; operator-facing device
    /// title from the raw PTP name (`ZR_6001234` → `Nikon ZR`).
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_resolveDisplayName")
    public func swiftCoreResolveDisplayName(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, rawName: jstring?
    ) -> jstring? {
        let name = swiftString(env, rawName) ?? ""
        let display = ConnectionProgressCopy.resolveDisplayName(
            rawName: name, savedCamera: nil)
        return javaString(env, display)
    }

    /// `NikonNative.linkHealthSnapshot(...)`; scores actual Android connection
    /// and frame-delivery observations through the portable health scorer and
    /// its hysteretic signal bars. Presence booleans keep unknown values
    /// distinct from a fabricated zero.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_linkHealthSnapshot")
    public func swiftCoreLinkHealthSnapshot(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, phase: jint,
        roundTripMilliseconds: jdouble, hasRoundTrip: jboolean, liveViewFPS: jdouble,
        hasLiveViewFPS: jboolean, targetLiveViewFPS: jdouble,
        secondsSinceLastGoodFrame: jdouble, hasLastGoodFrame: jboolean,
        consecutiveBadFrames: jint, recentCommandFailures: jint,
        isRecoveringStream: jboolean, isUSBTransport: jboolean, resetSignalBars: jboolean,
        throughputMegabitsPerSecond: jdouble, hasThroughput: jboolean
    ) -> jstring? {
        guard
            let snapshot = AndroidLinkHealthWire.snapshot(
                phaseRaw: Int(phase),
                roundTripMilliseconds: hasRoundTrip != 0 ? Double(roundTripMilliseconds) : nil,
                liveViewFPS: hasLiveViewFPS != 0 ? Double(liveViewFPS) : nil,
                targetLiveViewFPS: Double(targetLiveViewFPS),
                secondsSinceLastGoodFrame:
                    hasLastGoodFrame != 0 ? Double(secondsSinceLastGoodFrame) : nil,
                consecutiveBadFrames: Int(consecutiveBadFrames),
                recentCommandFailures: Int(recentCommandFailures),
                isRecoveringStream: isRecoveringStream != 0,
                isUSBTransport: isUSBTransport != 0,
                resetSignalBars: resetSignalBars != 0,
                throughputMegabitsPerSecond:
                    hasThroughput != 0 ? Double(throughputMegabitsPerSecond) : nil,
                // Read at the source instead of round-tripped through Kotlin, because these two
                // never left the process to begin with: an unparsable frame is dropped inside the
                // pump and never crosses JNI, so `consecutiveBadFrames` arrives here as a
                // permanent 0 and the scorer's -50 penalty could never fire; and the shell's
                // freshness is an ARRIVAL clock where iOS measures at decode. Same active-session
                // slot the RTT reader uses; `nil` whenever no pump is running.
                liveViewStreamHealth: facadeSessions.session(for: Int64(owner))?
                    .latestLiveViewStreamHealth()),
            let encoded = AndroidLinkHealthWire.encode(snapshot)
        else { return nil }
        return javaString(env, encoded)
    }

    /// `NikonNative.sessionRetryDelayMillis(...)`; the shared monitor reconnect
    /// schedule. Returns the wait before the next attempt, or a negative value
    /// once the automatic budget is spent (see `AndroidSessionRecoveryWire`).
    /// Kotlin owns no retry math of its own.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionRetryDelayMillis")
    public func swiftCoreSessionRetryDelayMillis(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, failures: jint, jitter: jdouble
    ) -> jlong {
        jlong(
            AndroidSessionRecoveryWire.retryDelayMilliseconds(
                failures: Int(failures), jitter: Double(jitter)))
    }

    /// `NikonNative.sessionMaxAutomaticAttempts()`; the shared attempt budget, so
    /// the Compose recovery affordance can show a truthful "attempt N of M".
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionMaxAutomaticAttempts")
    public func swiftCoreSessionMaxAutomaticAttempts(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?
    ) -> jint {
        jint(AndroidSessionRecoveryWire.maximumAutomaticAttempts)
    }

    /// `NikonNative.sessionNoteSessionDrop()`; records one session drop in the shared
    /// drop-storm ledger; `true` means automatic recovery must pause for the operator
    /// (reconnects that keep succeeding and dying young are churning the body's PTP
    /// stack toward its battery-pull wedge).
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionNoteSessionDrop")
    public func swiftCoreSessionNoteSessionDrop(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?
    ) -> jboolean {
        AndroidSessionRecoveryWire.noteSessionDrop() ? 1 : 0
    }

    /// `NikonNative.sessionDropsInStormWindow()`; drops inside the storm window, for the
    /// operator-facing count.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionDropsInStormWindow")
    public func swiftCoreSessionDropsInStormWindow(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?
    ) -> jint {
        jint(AndroidSessionRecoveryWire.dropsInStormWindow)
    }

    /// `NikonNative.sessionResetDropStormGuard()`; operator action (retry, disconnect,
    /// fresh connect) starts a fresh ledger.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionResetDropStormGuard")
    public func swiftCoreSessionResetDropStormGuard(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?
    ) {
        AndroidSessionRecoveryWire.resetDropStormGuard()
    }

    // MARK: - Camera session (PTP-IP)

    /// Kotlin-side listener for `sessionConnect`, resolved to global refs +
    /// method IDs so the connect thread can push into it.
    ///
    /// The raw pointers are a JNI global reference, process-wide `jmethodID`s,
    /// and the process-wide `JavaVM*`; all valid across threads per the JNI
    /// spec, hence `@unchecked Sendable`.
    private struct SessionListenerHandle: @unchecked Sendable {
        let vm: UnsafeMutablePointer<JavaVM?>
        let listener: jobject
        let onPhase: jmethodID
        let onConnected: jmethodID
        let onFailed: jmethodID
    }

    /// Kotlin-side listener for one active session's PTP-IP event stream.
    /// The global reference and method IDs remain valid on the Swift-owned
    /// event reader thread until its single terminal callback releases them.
    private struct SessionEventListenerHandle: @unchecked Sendable {
        let vm: UnsafeMutablePointer<JavaVM?>
        let listener: jobject
        let onEvent: jmethodID
        let onEnded: jmethodID
    }

    /// Every live facade session, keyed by the Kotlin connection owner. There
    /// is no "current" session: each session-scoped entry point names its
    /// owner, so multicam commands can never reach another camera's body.
    private let facadeSessions =
        AndroidSessionOwnerRegistry<PTPIPClientSession, AndroidUSBPTPTransport>()

    func captureAndroidFocusRackAccess(
        connectionOwner: Int64, cadence: NikonFocusRackCadence = .standard,
        isAdmitted: @escaping @Sendable () -> Bool
    ) -> NikonFocusRackAccess? {
        guard let session = facadeSessions.session(for: connectionOwner) else { return nil }
        return session.focusRackAccess(cadence: cadence) {
            facadeSessions.session(for: connectionOwner) === session && isAdmitted()
        }
    }

    /// Decodes the stable Kotlin strategy ordinal at the JNI boundary.
    ///
    /// Kotlin never sends raw PTP operations here: this only chooses one of
    /// the audited facade connection lifecycles.
    private func sessionConnectionStrategy(
        _ value: jint
    ) -> PTPIPClientSession.ConnectionStrategy? {
        switch value {
        case 0:
            return .savedProfile
        case 1:
            return .firstTimePairing
        case 2:
            return .restoreProfileThenPairing
        default:
            return nil
        }
    }

    /// `NikonNative.sessionConnect(host, connectionOwner, strategy, guid, listener)`; async
    /// connect: PTP-IP Init handshake + the selected Nikon establish sequence on a Swift
    /// background thread, with phases pushed to the listener (`onPhase`), ending in
    /// `onConnected` or `onFailed`. The established session is registered under `owner` for
    /// `sessionReadProperty` / `sessionDisconnect`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionConnect")
    public func swiftCoreSessionConnect(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, host: jstring?, owner: jlong,
        strategy: jint, guid: jbyteArray?, listener: jobject?
    ) {
        let fns = table(env)
        var vm: UnsafeMutablePointer<JavaVM?>?
        guard fns.GetJavaVM!(env, &vm) == JNI_OK, let vm else { return }
        guard let listener, let global = fns.NewGlobalRef!(env, listener) else { return }
        guard let cls = fns.GetObjectClass!(env, global),
            let onPhase = optionalInstanceMethod(
                env, cls, "onPhase", "(Ljava/lang/String;Ljava/lang/String;)V"),
            let onConnected = optionalInstanceMethod(
                env, cls, "onConnected",
                "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V"),
            let onFailed = optionalInstanceMethod(
                env, cls, "onFailed", "(ILjava/lang/String;)V")
        else {
            // Clear any pending NoSuchMethodError so a listener-resolution miss
            // cannot abort the Kotlin caller of sessionConnect.
            fns.ExceptionClear!(env)
            fns.DeleteGlobalRef!(env, global)
            return
        }
        let handle = SessionListenerHandle(
            vm: vm, listener: global, onPhase: onPhase, onConnected: onConnected,
            onFailed: onFailed)
        let hostString = swiftString(env, host) ?? ""
        let connectionOwner = Int64(owner)
        guard let connectionStrategy = sessionConnectionStrategy(strategy),
            let guidBytes = swiftBytes(env, guid, maximumCount: 16), guidBytes.count == 16
        else {
            let message = javaString(env, "Android provided an invalid camera connection identity.")
            var arguments = [jvalue(i: AndroidConnectFailure.other.rawValue), jvalue(l: message)]
            fns.CallVoidMethodA!(env, global, onFailed, &arguments)
            if let message { fns.DeleteLocalRef!(env, message) }
            fns.DeleteGlobalRef!(env, global)
            return
        }
        facadeSessions.beginConnection(owner: connectionOwner)?.close()
        Thread.detachNewThread {
            runSessionConnect(
                handle,
                host: hostString,
                owner: connectionOwner,
                guid: Data(guidBytes),
                strategy: connectionStrategy
            )
        }
    }

    /// `NikonNative.sessionConnectUsb(transport, host, cameraNameHint, connectionOwner, strategy,
    /// listener)`; async USB PTP connect. Kotlin retains Android USB ownership and
    /// provides raw endpoint I/O only; the Swift facade frames generic PTP
    /// containers, performs the same open/pair/identify sequence as Wi-Fi,
    /// and retains the raw transport for the active session lifetime.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionConnectUsb")
    public func swiftCoreSessionConnectUsb(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, transport: jobject?,
        host: jstring?, cameraNameHint: jstring?, owner: jlong, strategy: jint, listener: jobject?
    ) {
        let fns = table(env)
        var vm: UnsafeMutablePointer<JavaVM?>?
        guard fns.GetJavaVM!(env, &vm) == JNI_OK, let vm else {
            closeKotlinUSBTransport(env, transport)
            return
        }
        guard let listener, let global = fns.NewGlobalRef!(env, listener) else {
            closeKotlinUSBTransport(env, transport)
            return
        }
        guard let cls = fns.GetObjectClass!(env, global),
            let onPhase = optionalInstanceMethod(
                env, cls, "onPhase", "(Ljava/lang/String;Ljava/lang/String;)V"),
            let onConnected = optionalInstanceMethod(
                env, cls, "onConnected",
                "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V"),
            let onFailed = optionalInstanceMethod(
                env, cls, "onFailed", "(ILjava/lang/String;)V")
        else {
            // Clear any pending NoSuchMethodError so a listener-resolution miss
            // cannot abort the Kotlin caller of sessionConnectUsb.
            fns.ExceptionClear!(env)
            fns.DeleteGlobalRef!(env, global)
            closeKotlinUSBTransport(env, transport)
            return
        }
        let listenerHandle = SessionListenerHandle(
            vm: vm, listener: global, onPhase: onPhase, onConnected: onConnected,
            onFailed: onFailed)
        guard let connectionStrategy = sessionConnectionStrategy(strategy) else {
            closeKotlinUSBTransport(env, transport)
            let message = javaString(env, "Android provided an invalid camera connection strategy.")
            var arguments = [jvalue(i: AndroidConnectFailure.other.rawValue), jvalue(l: message)]
            fns.CallVoidMethodA!(env, global, onFailed, &arguments)
            if let message { fns.DeleteLocalRef!(env, message) }
            fns.DeleteGlobalRef!(env, global)
            return
        }
        guard let transportHandle = JNIUSBPTPTransportHandle(env: env, transport: transport) else {
            // Transport GetMethodID failures clear their own pending exceptions;
            // still clear here so a future miss cannot escape to Kotlin.
            fns.ExceptionClear!(env)
            closeKotlinUSBTransport(env, transport)
            let message = javaString(env, "Android could not initialize the USB camera transport.")
            var arguments = [jvalue(i: AndroidConnectFailure.other.rawValue), jvalue(l: message)]
            fns.CallVoidMethodA!(env, global, onFailed, &arguments)
            if let message { fns.DeleteLocalRef!(env, message) }
            fns.DeleteGlobalRef!(env, global)
            return
        }
        let hostString = swiftString(env, host) ?? ""
        let cameraName = swiftString(env, cameraNameHint) ?? ""
        let facadeTransport = AndroidUSBPTPTransport(rawIO: transportHandle)
        let connectionOwner = Int64(owner)
        facadeSessions.beginConnection(
            owner: connectionOwner,
            pendingTransport: facadeTransport
        )?.close()
        Thread.detachNewThread {
            runUSBSessionConnect(
                listenerHandle,
                transport: facadeTransport,
                host: hostString,
                cameraNameHint: cameraName,
                owner: connectionOwner,
                strategy: connectionStrategy
            )
        }
    }

    /// Connect-thread body: attaches to the JVM, drives the blocking session
    /// establishment, and pushes phases/terminal callbacks to the listener.
    private func runSessionConnect(
        _ handle: SessionListenerHandle,
        host: String,
        owner: Int64,
        guid: Data,
        strategy: PTPIPClientSession.ConnectionStrategy
    ) {
        // SAFETY: JavaVM handle and invoke table are JVM-provided and non-nil.
        let invoke = handle.vm.pointee!.pointee
        var envOut: UnsafeMutablePointer<JNIEnv?>?
        guard invoke.AttachCurrentThread!(handle.vm, &envOut, nil) == JNI_OK,
            let env = envOut
        else {
            facadeSessions.clearPendingConnection(owner: owner)?.close()
            return
        }
        defer { _ = invoke.DetachCurrentThread!(handle.vm) }
        let fns = table(env)
        defer { fns.DeleteGlobalRef!(env, handle.listener) }

        func callStrings(_ method: jmethodID, _ values: [String]) {
            let jValues = values.map { javaString(env, $0) }
            var args = jValues.map { jvalue(l: $0) }
            fns.CallVoidMethodA!(env, handle.listener, method, &args)
            for value in jValues where value != nil {
                fns.DeleteLocalRef!(env, value)
            }
        }

        /// Terminal failure: the typed `AndroidConnectFailure` code, then the message.
        func callFailed(_ error: Error, message: String) {
            let jMessage = javaString(env, message)
            var args = [jvalue(i: AndroidConnectFailure(error).rawValue), jvalue(l: jMessage)]
            fns.CallVoidMethodA!(env, handle.listener, handle.onFailed, &args)
            if let jMessage { fns.DeleteLocalRef!(env, jMessage) }
        }

        do {
            let session = try PTPIPClientSession.connect(
                host: host,
                guid: guid,
                strategy: strategy,
                onPhase: { phase, detail in
                    callStrings(handle.onPhase, [String(describing: phase), detail])
                },
                onConnectTrace: { line in
                    callStrings(handle.onPhase, ["connect.gate", line])
                }
            )
            let completion = facadeSessions.completeConnection(
                owner: owner,
                session: session
            )
            guard completion.accepted else {
                // A cancellation or newer request won the race. Release this
                // local session without publishing a stale Kotlin success.
                session.disconnect()
                return
            }
            if let displaced = completion.displacedSession {
                MediaBrowseCursorRegistry.shared.cancel(session: displaced)
                displaced.disconnect()
            }
            callStrings(
                handle.onConnected,
                [
                    session.identity.displayName, session.identity.model,
                    session.identity.serialNumber,
                ])
        } catch {
            facadeSessions.clearPendingConnection(owner: owner)?.close()
            callFailed(error, message: error.localizedDescription)
        }
    }

    /// Connect-thread body for a platform-claimed USB interface. This mirrors
    /// `runSessionConnect` exactly so JNI listener ownership and terminal
    /// cleanup remain identical across Wi-Fi and USB sessions.
    private func runUSBSessionConnect(
        _ handle: SessionListenerHandle,
        transport: AndroidUSBPTPTransport,
        host: String,
        cameraNameHint: String,
        owner: Int64,
        strategy: PTPIPClientSession.ConnectionStrategy
    ) {
        // SAFETY: JavaVM handle and invoke table are JVM-provided and non-nil.
        let invoke = handle.vm.pointee!.pointee
        var envOut: UnsafeMutablePointer<JNIEnv?>?
        guard invoke.AttachCurrentThread!(handle.vm, &envOut, nil) == JNI_OK,
            let env = envOut
        else {
            facadeSessions.clearPendingConnection(owner: owner)?.close()
            transport.close()
            return
        }
        defer { _ = invoke.DetachCurrentThread!(handle.vm) }
        let fns = table(env)
        defer { fns.DeleteGlobalRef!(env, handle.listener) }

        func callStrings(_ method: jmethodID, _ values: [String]) {
            let jValues = values.map { javaString(env, $0) }
            var args = jValues.map { jvalue(l: $0) }
            fns.CallVoidMethodA!(env, handle.listener, method, &args)
            for value in jValues where value != nil {
                fns.DeleteLocalRef!(env, value)
            }
        }

        /// Terminal failure: the typed `AndroidConnectFailure` code, then the message.
        func callFailed(_ error: Error, message: String) {
            let jMessage = javaString(env, message)
            var args = [jvalue(i: AndroidConnectFailure(error).rawValue), jvalue(l: jMessage)]
            fns.CallVoidMethodA!(env, handle.listener, handle.onFailed, &args)
            if let jMessage { fns.DeleteLocalRef!(env, jMessage) }
        }

        do {
            let session = try PTPIPClientSession.connectUSB(
                transport: transport,
                host: host,
                cameraNameHint: cameraNameHint,
                strategy: strategy,
                onPhase: { phase, detail in
                    callStrings(handle.onPhase, [String(describing: phase), detail])
                },
                onConnectTrace: { line in
                    callStrings(handle.onPhase, ["connect.gate", line])
                }
            )
            let completion = facadeSessions.completeConnection(
                owner: owner,
                session: session
            )
            guard completion.accepted else {
                // `sessionDisconnect` or a newer USB request won the race.
                // Do not publish a late success into Kotlin.
                session.disconnect()
                return
            }
            if let displaced = completion.displacedSession {
                MediaBrowseCursorRegistry.shared.cancel(session: displaced)
                displaced.disconnect()
            }
            callStrings(
                handle.onConnected,
                [
                    session.identity.displayName, session.identity.model,
                    session.identity.serialNumber,
                ])
        } catch let error as USBHandshakeError {
            facadeSessions.clearPendingConnection(owner: owner)?.close()
            transport.close()
            callStrings(handle.onPhase, [error.diagnosticPhase, ""])
            callFailed(error, message: error.localizedDescription)
        } catch {
            facadeSessions.clearPendingConnection(owner: owner)?.close()
            transport.close()
            callFailed(error, message: error.localizedDescription)
        }
    }

    /// `NikonNative.sessionReadProperty(code): String?`; reads one camera
    /// property through the owner's session, decoded by the core (battery →
    /// percent, others → raw hex). Null when disconnected or rejected.
    /// Blocking; Kotlin calls it from `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionReadProperty")
    public func swiftCoreSessionReadProperty(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, code: jint
    ) -> jstring? {
        guard let session = facadeSessions.session(for: Int64(owner)),
            let value = try? session.readPropertyDisplayValue(code: UInt32(bitPattern: code))
        else { return nil }
        return javaString(env, value)
    }

    /// `NikonNative.sessionCapabilityScan(recording): String?`; the read-only capability scan
    /// as the text a diagnostics export carries. Null when no session is active. Blocking for
    /// up to the scan's descriptor budget; Kotlin calls it from `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionCapabilityScan")
    public func swiftCoreSessionCapabilityScan(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, recording: jboolean
    ) -> jstring? {
        guard let session = facadeSessions.session(for: Int64(owner)) else { return nil }
        return javaString(env, session.capabilityScan(isRecording: recording != 0).rendered)
    }

    /// `NikonNative.sessionLatestRoundTripMilliseconds(): Double`; latest
    /// successful serialized PTP command RTT. NaN is the explicit unavailable
    /// sentinel before a transaction and after session teardown.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionLatestRoundTripMilliseconds")
    public func swiftCoreSessionLatestRoundTripMilliseconds(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jdouble {
        guard
            let value = facadeSessions.session(for: Int64(owner))?
                .latestCommandRoundTripMilliseconds(),
            value.isFinite, value > 0
        else { return Double.nan }
        return value
    }

    /// `NikonNative.sessionRefreshPropertySnapshot(request, recording, propertyCode): String?`;
    /// performs one bounded semantic Android monitor refresh. Kotlin supplies
    /// only a lifecycle selector, recording state, and a raw `DevicePropChanged`
    /// value that it already received; Swift owns the property-code allowlist,
    /// PTP reads, byte decoders, storage lookup, and semantic wire shape.
    /// Blocking; Kotlin invokes it from `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionRefreshPropertySnapshot")
    public func swiftCoreSessionRefreshPropertySnapshot(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, request: jint,
        recording: jboolean, propertyCode: jlong
    ) -> jstring? {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return javaString(
                env,
                AndroidCameraPropertyReadbackWire.encode(
                    AndroidCameraPropertyReadback(
                        result: .noSession, properties: PTPCameraPropertySnapshot(), storage: nil)))
        }

        let refreshRequest: AndroidCameraPropertyRefreshRequest
        switch request {
        case 0:
            refreshRequest = .bootstrap
        case 1:
            refreshRequest = .next(isRecording: recording != 0)
        case 2:
            guard propertyCode >= 0, propertyCode <= jlong(UInt32.max) else {
                return javaString(
                    env,
                    AndroidCameraPropertyReadbackWire.encode(
                        AndroidCameraPropertyReadback(
                            result: .unsupported, properties: PTPCameraPropertySnapshot(),
                            storage: nil)))
            }
            refreshRequest = .propertyChanged(UInt32(propertyCode))
        case 3:
            refreshRequest = .evIndicator
        case 4:
            refreshRequest = .selector
        case 5:
            refreshRequest = .autoExposure
        default:
            return javaString(
                env,
                AndroidCameraPropertyReadbackWire.encode(
                    AndroidCameraPropertyReadback(
                        result: .unsupported,
                        properties: PTPCameraPropertySnapshot(),
                        storage: nil)))
        }
        return javaString(
            env,
            AndroidCameraPropertyReadbackWire.encode(
                session.refreshAndroidPropertySnapshot(refreshRequest)))
    }

    /// `NikonNative.sessionConfigureLiveView(...)`; applies a shared-policy
    /// request before the Android live-view pump starts. The PTP writes are
    /// limited to preview size/compression and the interval only paces preview
    /// pulls, so no recording setting can change through this entry point.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionConfigureLiveView")
    public func swiftCoreSessionConfigureLiveView(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, imageSize: jint,
        compression: jint, frameIntervalNanoseconds: jlong
    ) -> jboolean {
        guard
            let size = UInt8(exactly: imageSize),
            let compression = UInt8(exactly: compression),
            frameIntervalNanoseconds >= 0
        else { return 0 }
        let applied =
            facadeSessions.session(for: Int64(owner))?.configureLiveView(
                imageSize: size,
                compression: compression,
                frameIntervalNanoseconds: UInt64(frameIntervalNanoseconds)) ?? false
        return applied ? 1 : 0
    }

    /// `NikonNative.sessionStartEventStream(listener)`; starts the active
    /// facade session's dedicated PTP-IP event reader. Valid raw event codes,
    /// transaction IDs, and UINT32 parameters cross as primitives; Kotlin
    /// decides which established event semantics to apply. The native reader
    /// owns the global listener reference until `onEnded` fires exactly once.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionStartEventStream")
    public func swiftCoreSessionStartEventStream(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, listener: jobject?
    ) {
        let fns = table(env)
        var vm: UnsafeMutablePointer<JavaVM?>?
        guard fns.GetJavaVM!(env, &vm) == JNI_OK, let vm else { return }
        guard let listener, let global = fns.NewGlobalRef!(env, listener) else { return }
        guard let cls = fns.GetObjectClass!(env, global),
            let onEvent = optionalInstanceMethod(env, cls, "onEvent", "(IJ[J)V"),
            let onEnded = optionalInstanceMethod(
                env, cls, "onEnded", "(Ljava/lang/String;)V")
        else {
            fns.ExceptionClear!(env)
            fns.DeleteGlobalRef!(env, global)
            return
        }
        let handle = SessionEventListenerHandle(
            vm: vm, listener: global, onEvent: onEvent, onEnded: onEnded)

        /// Failure before a Swift-owned reader exists: invoke the callback on
        /// the JVM-owned caller thread and only release the global reference.
        func endOnCallerThread(_ message: String?) {
            let value = message.flatMap { javaString(env, $0) }
            var args = [jvalue(l: value)]
            fns.CallVoidMethodA!(env, global, onEnded, &args)
            if let value { fns.DeleteLocalRef!(env, value) }
            fns.DeleteGlobalRef!(env, global)
        }

        guard let session = facadeSessions.session(for: Int64(owner)) else {
            endOnCallerThread("Not connected to a camera.")
            return
        }
        do {
            try session.startEventDrain(
                onEvent: { pushSessionEvent(handle, event: $0) },
                onEnded: { finishSessionEventStream(handle, message: $0) })
        } catch {
            endOnCallerThread(error.localizedDescription)
        }
    }

    /// Delivers one parsed PTP event from the Swift-owned event reader. PTP
    /// UINT16/UINT32 fields fit losslessly in signed JVM `Int`/`Long`; Kotlin
    /// exposes them as non-negative raw values rather than guessing unknown
    /// Nikon semantics.
    private func pushSessionEvent(_ handle: SessionEventListenerHandle, event: PTPEvent) {
        // SAFETY: JavaVM handle and invoke table are JVM-provided and non-nil.
        let invoke = handle.vm.pointee!.pointee
        var envOut: UnsafeMutablePointer<JNIEnv?>?
        guard invoke.AttachCurrentThread!(handle.vm, &envOut, nil) == JNI_OK,
            let env = envOut
        else { return }
        let fns = table(env)
        let parameters = event.parameters.map(Int64.init)
        guard let parameterArray = javaLongArray(env, parameters) else { return }
        var args = [
            jvalue(i: jint(event.rawEventCode)),
            jvalue(j: Int64(event.transactionID)),
            jvalue(l: parameterArray),
        ]
        fns.CallVoidMethodA!(env, handle.listener, handle.onEvent, &args)
        fns.DeleteLocalRef!(env, parameterArray)
    }

    /// Terminal event-reader callback: it releases the listener global
    /// reference and detaches the one Swift-owned thread that delivered the
    /// stream. It is intentionally separate from the caller-thread fast-fail
    /// path above so the JVM is never detached by a JVM-owned thread.
    private func finishSessionEventStream(
        _ handle: SessionEventListenerHandle, message: String?
    ) {
        // SAFETY: JavaVM handle and invoke table are JVM-provided and non-nil.
        let invoke = handle.vm.pointee!.pointee
        var envOut: UnsafeMutablePointer<JNIEnv?>?
        guard invoke.AttachCurrentThread!(handle.vm, &envOut, nil) == JNI_OK,
            let env = envOut
        else { return }
        let fns = table(env)
        let value = message.flatMap { javaString(env, $0) }
        var args = [jvalue(l: value)]
        fns.CallVoidMethodA!(env, handle.listener, handle.onEnded, &args)
        if let value { fns.DeleteLocalRef!(env, value) }
        fns.DeleteGlobalRef!(env, handle.listener)
        _ = invoke.DetachCurrentThread!(handle.vm)
    }

    /// Stable scalar results for `NikonNative.sessionSetRecording`. Kotlin maps
    /// these to its typed `CameraRecordingException` hierarchy; no protocol
    /// error string crosses the JNI boundary as unstructured control flow.
    private enum RecordingCommandResult: jint {
        case accepted = 0
        case noSession = 1
        case mediaBusy = 2
        case rejected = 3
        case transportFailed = 4
    }

    /// Stable scalar results for `NikonNative.sessionApplyControl`. Kotlin maps
    /// these to its typed `CameraControlException` hierarchy; Nikon property
    /// bytes and protocol errors never cross the JNI boundary as unstructured
    /// control flow.
    private enum ControlCommandResult: jint {
        case accepted = 0
        case noSession = 1
        case mediaBusy = 2
        case unsupported = 3
        case rejected = 4
        case transportFailed = 5
        case readbackMismatch = 6
        // The camera's refusal, classified by the shared Nikon rule (`ControlRefusal`).
        case refusedBusy = 7
        case refusedNotAllowed = 8
        case refusedControlLocked = 9
        case refusedValue = 10
        case refusedUnsupported = 11
        case refusedDialOwned = 12

        init(refusal: ControlRefusal?) {
            switch refusal {
            case .cameraBusy: self = .refusedBusy
            case .notAllowedNow: self = .refusedNotAllowed
            case .controlLocked: self = .refusedControlLocked
            case .valueNotAccepted: self = .refusedValue
            case .notSupported: self = .refusedUnsupported
            case .setOnCameraDial: self = .refusedDialOwned
            case .notApplied: self = .readbackMismatch
            case .refused, nil: self = .rejected
            }
        }
    }

    /// Stable scalar results for direct AF-area moves and authoritative resets.
    private enum FocusCommandResult: jint {
        case accepted = 0
        case noSession = 1
        case mediaBusy = 2
        case unavailable = 3
        case rejected = 4
        case transportFailed = 5
    }

    /// `NikonNative.sessionInitiateStillCapture(preserveFocus: Boolean): Int`; fires one still
    /// release to the card. 0 = the release started; poll `sessionPollStillRelease` between
    /// frames for completion. `preserveFocus` skips the AF-driving step so a focus set with
    /// the dial survives the shutter.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionInitiateStillCapture")
    public func swiftCoreSessionInitiateStillCapture(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong,
        preserveFocus: jboolean
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return RecordingCommandResult.noSession.rawValue
        }
        do {
            try session.initiateStillCapture(preserveFocus: preserveFocus != 0)
            return RecordingCommandResult.accepted.rawValue
        } catch let error as PTPIPClientSessionError {
            switch error {
            case .mediaModeActive, .mediaModeRequired:
                return RecordingCommandResult.mediaBusy.rawValue
            case .operationRejected:
                return RecordingCommandResult.rejected.rawValue
            default:
                return RecordingCommandResult.transportFailed.rawValue
            }
        } catch {
            return RecordingCommandResult.transportFailed.rawValue
        }
    }

    /// `NikonNative.sessionPollStillRelease(): Int`; one `DeviceReady` poll
    /// while a release is in flight: 0 complete, 1 in progress, 2 bulb/time
    /// open shutter, 3 failed, negatives for session/transport faults.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionPollStillRelease")
    public func swiftCoreSessionPollStillRelease(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else { return -1 }
        do {
            switch try session.pollStillReleaseReadiness() {
            case .complete: return 0
            case .inProgress: return 1
            case .openShutterInProgress: return 2
            case .failed: return 3
            }
        } catch {
            return -2
        }
    }

    /// `NikonNative.sessionTerminateStillCapture(): Int`; ends a bulb/time
    /// exposure or stops a running burst; frames captured so far are kept.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionTerminateStillCapture")
    public func swiftCoreSessionTerminateStillCapture(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return RecordingCommandResult.noSession.rawValue
        }
        do {
            try session.terminateStillCapture()
            return RecordingCommandResult.accepted.rawValue
        } catch let error as PTPIPClientSessionError {
            switch error {
            case .mediaModeActive, .mediaModeRequired:
                return RecordingCommandResult.mediaBusy.rawValue
            case .operationRejected:
                return RecordingCommandResult.rejected.rawValue
            default:
                return RecordingCommandResult.transportFailed.rawValue
            }
        } catch {
            return RecordingCommandResult.transportFailed.rawValue
        }
    }

    /// `NikonNative.sessionSetStillBurstBracket(active): Int`; opens/closes the
    /// continuous-burst remote-mode bracket (burst ceiling only persists while
    /// remote mode is held). [verify-on-HW]
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionSetStillBurstBracket")
    public func swiftCoreSessionSetStillBurstBracket(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, active: jboolean
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return RecordingCommandResult.noSession.rawValue
        }
        do {
            try session.setStillBurstBracket(active: active != 0)
            return RecordingCommandResult.accepted.rawValue
        } catch let error as PTPIPClientSessionError {
            switch error {
            case .mediaModeActive, .mediaModeRequired:
                return RecordingCommandResult.mediaBusy.rawValue
            case .operationRejected:
                return RecordingCommandResult.rejected.rawValue
            default:
                return RecordingCommandResult.transportFailed.rawValue
            }
        } catch {
            return RecordingCommandResult.transportFailed.rawValue
        }
    }

    /// `NikonNative.sessionApplyControl(control, label): Int`; validates the
    /// semantic Kotlin selector, then applies its human-readable selection on
    /// the owner's facade session. Swift resolves every Nikon property ID and
    /// data payload through `PTPCameraPropertyWrite`, including Kelvin's
    /// mode-then-temperature sequence. Kotlin invokes this blocking call from
    /// `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionApplyControl")
    public func swiftCoreSessionApplyControl(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, control: jint,
        label: jstring?
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return ControlCommandResult.noSession.rawValue
        }
        guard let cameraControl = AndroidCameraControlWire.control(selector: Int(control)) else {
            return ControlCommandResult.unsupported.rawValue
        }
        let selection = swiftString(env, label) ?? ""
        do {
            try session.applyAndroidControl(cameraControl, label: selection)
            return ControlCommandResult.accepted.rawValue
        } catch let error as PTPIPClientSessionError {
            switch error {
            case .mediaModeActive, .mediaModeRequired:
                return ControlCommandResult.mediaBusy.rawValue
            case .unsupportedControl, .unsupportedAndroidControl:
                return ControlCommandResult.unsupported.rawValue
            case .controlReadbackMismatch:
                return ControlCommandResult.readbackMismatch.rawValue
            case .operationRejected:
                return ControlCommandResult(refusal: session.controlRefusal(for: error)).rawValue
            default:
                return ControlCommandResult.transportFailed.rawValue
            }
        } catch {
            return ControlCommandResult.transportFailed.rawValue
        }
    }

    /// `NikonNative.sessionHoldRemoteMode(owner): Int`; enters remote mode and holds it for the
    /// session (`PTPIPClientSession.holdRemoteMode`). Returns the `sessionApplyControl` results:
    /// accepted, no session, media busy, a classified refusal, or transport failed.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionHoldRemoteMode")
    public func swiftCoreSessionHoldRemoteMode(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return ControlCommandResult.noSession.rawValue
        }
        do {
            try session.holdRemoteMode()
            return ControlCommandResult.accepted.rawValue
        } catch let error as PTPIPClientSessionError {
            switch error {
            case .mediaModeActive, .mediaModeRequired:
                return ControlCommandResult.mediaBusy.rawValue
            case .operationRejected(_, let response):
                return ControlCommandResult(refusal: ControlRefusal(nikonResponse: response)).rawValue
            default:
                return ControlCommandResult.transportFailed.rawValue
            }
        } catch {
            return ControlCommandResult.transportFailed.rawValue
        }
    }

    /// `NikonNative.sessionMFDrive(towardNear, pulses): Int`; one relative
    /// manual-focus drive with its classified outcome: 0 complete,
    /// 1 end of travel, 2 amount too small, -1 no session, or
    /// `0x10000 | responseCode` for a body refusal (the shell surfaces a
    /// non-drivable lens once with that code). Blocking; Kotlin calls it from
    /// `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionMFDrive")
    public func swiftCoreSessionMFDrive(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong,
        towardNear: jboolean, pulses: jint
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else { return -1 }
        let bounded = UInt32(min(max(Int(pulses), 1), 32767))
        switch session.mfDrive(towardNear: towardNear != 0, pulses: bounded) {
        case .complete: return 0
        case .endOfTravel: return 1
        case .stepTooSmall: return 2
        case .refused(let code): return jint(0x10000 | Int32(code.rawValue))
        }
    }

    /// `NikonNative.sessionStartOpenCapture(sort): Long`; starts the body's own
    /// focus shift (2) or interval timer (1) run. Non-negative on success:
    /// shots in the low 32 bits, seconds above them. Negative on failure: -1 no
    /// session, -2 media mode busy, -3 no answer, `-(0x10000 + code)` for a
    /// body refusal with its raw response code. Blocking.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionStartOpenCapture")
    public func swiftCoreSessionStartOpenCapture(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, sort: jint
    ) -> jlong {
        guard let session = facadeSessions.session(for: Int64(owner)) else { return -1 }
        guard let captureSort = NikonOpenCaptureSort(rawValue: UInt32(clamping: Int(sort))) else {
            return -(0x10000 + 0x201D)  // Invalid_Parameter
        }
        return jlong(AndroidOpenCaptureWire.start { try session.startOpenCapture(captureSort) })
    }

    /// `NikonNative.sessionStopOpenCapture(): Int`; asks the body to stop its
    /// open capture run: 0 stopped (or already over), -1 no session, -2 media
    /// mode busy, -3 no answer, otherwise the body's raw refusal code. Blocking.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionStopOpenCapture")
    public func swiftCoreSessionStopOpenCapture(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else { return -1 }
        return jint(AndroidOpenCaptureWire.stop { try session.stopOpenCapture() })
    }

    /// `NikonNative.sessionOpenCaptureInfo(sort): String?`; the body's open
    /// capture state as `"<condition> <shots> <seconds>"` (condition 0 stopped,
    /// 1 interval timer, 2 focus shift), or null when the body lacks the
    /// operation or does not answer. Blocking.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionOpenCaptureInfo")
    public func swiftCoreSessionOpenCaptureInfo(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, sort: jint
    ) -> jstring? {
        guard let session = facadeSessions.session(for: Int64(owner)),
            let captureSort = NikonOpenCaptureSort(rawValue: UInt32(clamping: Int(sort))),
            let info = session.openCaptureInfo(captureSort)
        else { return nil }
        return javaString(env, AndroidOpenCaptureWire.info(info))
    }

    /// Publishes stop for a run prepared directly by a shared Swift controller.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionRequestActiveFocusRackStop")
    public func swiftCoreSessionRequestActiveFocusRackStop(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) {
        facadeSessions.session(for: Int64(owner))?.requestActiveFocusRackStop()
    }

    /// `NikonNative.sessionChangeAfArea(x, y): Int`; passes semantic scalar
    /// coordinates into the Swift-owned Nikon transaction layer.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionChangeAfArea")
    public func swiftCoreSessionChangeAfArea(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, x: jint, y: jint
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return FocusCommandResult.noSession.rawValue
        }
        guard x >= 0, y >= 0 else { return FocusCommandResult.unavailable.rawValue }
        do {
            try session.changeAfArea(x: UInt32(x), y: UInt32(y))
            return FocusCommandResult.accepted.rawValue
        } catch {
            return focusCommandResult(for: error).rawValue
        }
    }

    /// `NikonNative.sessionChangeAfAreaWithStyle(owner, x, y, style): Int`; the same AF move with
    /// the operator's touch focus style (0 Auto, 1 Instant, 2 Cinematic; anything else is Auto).
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionChangeAfAreaWithStyle")
    public func swiftCoreSessionChangeAfAreaWithStyle(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, x: jint, y: jint,
        style: jint
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return FocusCommandResult.noSession.rawValue
        }
        guard x >= 0, y >= 0 else { return FocusCommandResult.unavailable.rawValue }
        do {
            try session.changeAfArea(
                x: UInt32(x), y: UInt32(y), style: NikonTouchFocusStyle(wireValue: Int(style)))
            return FocusCommandResult.accepted.rawValue
        } catch {
            return focusCommandResult(for: error).rawValue
        }
    }

    /// `NikonNative.sessionPowerZoom(direction, speed): Int`; starts the power zoom toward wide
    /// (1) or tele (2) at a menu speed (-5 to +5), or stops it (0). Returns the focus command
    /// result codes. OK only says a PZ lens is mounted; the shell reads `FocalLength` for motion.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionPowerZoom")
    public func swiftCoreSessionPowerZoom(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, direction: jint,
        speed: jint
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return FocusCommandResult.noSession.rawValue
        }
        let drive: NikonPowerZoomDirection?
        switch direction {
        case 0: drive = nil
        case 1: drive = .wide
        case 2: drive = .tele
        default: return FocusCommandResult.unavailable.rawValue
        }
        do {
            try session.powerZoom(drive, speed: Int(speed))
            return FocusCommandResult.accepted.rawValue
        } catch {
            return focusCommandResult(for: error).rawValue
        }
    }

    /// `NikonNative.sessionResetFocusPoint(): Int`; runs the shared-policy reset
    /// using camera-owned focus metadata and properties only.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionResetFocusPoint")
    public func swiftCoreSessionResetFocusPoint(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return FocusCommandResult.noSession.rawValue
        }
        do {
            try session.resetFocusPoint()
            return FocusCommandResult.accepted.rawValue
        } catch {
            return focusCommandResult(for: error).rawValue
        }
    }

    private func focusCommandResult(for error: Error) -> FocusCommandResult {
        guard let sessionError = error as? PTPIPClientSessionError else {
            return .transportFailed
        }
        switch sessionError {
        case .mediaModeActive, .mediaModeRequired:
            return .mediaBusy
        case .focusStateUnavailable, .unsupportedControl:
            return .unavailable
        case .operationRejected:
            return .rejected
        case .timeout:
            // A slow answer while the body is mid-AF is a soft refusal, not a
            // dead link; the session stays up and the live-view pump is the
            // authority on genuine transport loss. Surfacing it as
            // "connection failed" scared operators off a healthy session.
            return .rejected
        default:
            return .transportFailed
        }
    }

    /// `NikonNative.sessionDisconnect(connectionOwner)`; graceful teardown of
    /// only that attempt's active or pending session: best-effort
    /// `CloseSession` then the owned transport. A stale cancellation is a
    /// no-op when a newer owner is active.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionDisconnect")
    public func swiftCoreSessionDisconnect(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) {
        let removed = facadeSessions.takeOwnedConnection(owner: Int64(owner))
        removed.pendingTransport?.close()
        if let session = removed.session {
            MediaBrowseCursorRegistry.shared.cancel(session: session)
            session.disconnect()
        }
    }

    // MARK: - Live view

    /// Kotlin-side `LiveFrameListener`, resolved to a global ref + method IDs
    /// so the facade's pump thread can push into it.
    ///
    /// The raw pointers are a JNI global reference, process-wide `jmethodID`s,
    /// and the process-wide `JavaVM*`; all valid across threads per the JNI
    /// spec, hence `@unchecked Sendable`.
    private enum LiveFrameCallback: Sendable {
        case legacy
        case metadata
        case fullMetadata
        /// Full metadata plus the body-rotation byte (vertical mode).
        case rotation
    }

    private struct LiveFrameListenerHandle: @unchecked Sendable {
        let vm: UnsafeMutablePointer<JavaVM?>
        let listener: jobject
        let onFrame: jmethodID
        /// Additive callback level resolved from the Kotlin listener.
        let callback: LiveFrameCallback
        let onLevelValidity: jmethodID?
        let onHeaderValidity: jmethodID?
        /// `onRecordRemaining(J)V`: the header's remaining record time, `-1` for none.
        let onRecordRemaining: jmethodID?
        let onEnded: jmethodID
    }

    /// `NikonNative.sessionStartLiveView(listener)`; starts live view on the
    /// owner's session (blocking `StartLiveView` + readiness poll on the caller
    /// thread) and pumps JPEG frames to
    /// `listener.onFrameWithFullMetadata(jpeg, timestampNanos, isRecording,
    /// audio, focus, level, timecode...)` from the facade's pump thread. The
    /// focus/level and audio-only descriptors remain fallbacks for listeners
    /// that have not adopted the newest additive callback. `onEnded` fires
    /// exactly once when the stream ends; stop, disconnect, a transport error, or
    /// (immediately, on the calling thread) when the owner has no session or
    /// the start fails.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionStartLiveView")
    public func swiftCoreSessionStartLiveView(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, listener: jobject?
    ) {
        let fns = table(env)
        var vm: UnsafeMutablePointer<JavaVM?>?
        guard fns.GetJavaVM!(env, &vm) == JNI_OK, let vm else { return }
        guard let listener, let global = fns.NewGlobalRef!(env, listener) else { return }
        guard let cls = fns.GetObjectClass!(env, global),
            let onEnded = optionalInstanceMethod(env, cls, "onEnded", "()V")
        else {
            fns.DeleteGlobalRef!(env, global)
            return
        }
        // Keep the established `onFrame([BJZDDDDZ)V` ABI alive. A newer
        // listener receives one richer callback per frame; an older one keeps
        // receiving its exact legacy payload rather than failing start-up.
        let rotationFrame = optionalInstanceMethod(
            env, cls, "onFrameWithRotation", "([BJZDDDDZZIIIZZI[IZDDDZIIIII)V")
        let fullMetadataFrame = optionalInstanceMethod(
            env, cls, "onFrameWithFullMetadata", "([BJZDDDDZZIIIZZI[IZDDDZIIII)V")
        let metadataFrame = optionalInstanceMethod(
            env, cls, "onFrameWithMetadata", "([BJZDDDDZZIIIZZI[IZDDD)V")
        guard
            let onFrame = rotationFrame
                ?? fullMetadataFrame
                ?? metadataFrame
                ?? optionalInstanceMethod(
                    env, cls, "onFrame", "([BJZDDDDZ)V")
        else {
            fns.DeleteGlobalRef!(env, global)
            return
        }
        let callback: LiveFrameCallback =
            if rotationFrame != nil {
                .rotation
            } else if fullMetadataFrame != nil {
                .fullMetadata
            } else if metadataFrame != nil {
                .metadata
            } else {
                .legacy
            }
        let handle = LiveFrameListenerHandle(
            vm: vm,
            listener: global,
            onFrame: onFrame,
            callback: callback,
            onLevelValidity: optionalInstanceMethod(env, cls, "onLevelValidity", "(ZZ)V"),
            onHeaderValidity: optionalInstanceMethod(env, cls, "onHeaderValidity", "(ZZ)V"),
            onRecordRemaining: optionalInstanceMethod(env, cls, "onRecordRemaining", "(J)V"),
            onEnded: onEnded)

        /// Terminal path on the CALLING (JVM-owned) thread: report the end and
        /// release the listener without ever detaching this thread.
        func endOnCallerThread() {
            var noArguments = jvalue()
            fns.CallVoidMethodA!(env, global, onEnded, &noArguments)
            fns.DeleteGlobalRef!(env, global)
        }

        guard let session = facadeSessions.session(for: Int64(owner)) else {
            endOnCallerThread()
            return
        }
        do {
            // Both callbacks run on the ONE pump thread, `onEnded` last;
            // that ordering is what makes the attach-per-callback /
            // detach-once-at-the-end pairing below sound.
            try session.startLiveView(
                onFrame: { frame, timestampNanos in
                    let audio = LiveAudioMeterWire(sound: frame.sound)
                    let focus = LiveViewFocusWire(focus: frame.focus)
                    let level = LiveViewLevelWire(level: frame.level)
                    pushLiveFrame(
                        handle, jpeg: frame.jpeg, timestampNanos: timestampNanos,
                        isRecording: frame.isRecording, audio: audio, focus: focus, level: level,
                        timecode: frame.timecode, rotation: jint(frame.rotation.rawValue),
                        remainingRecordTime: frame.remainingRecordTime)
                },
                onEnded: { finishLiveFrameStream(handle) })
        } catch {
            endOnCallerThread()
        }
    }

    /// `NikonNative.sessionStopLiveView(connectionOwner)`: stops that owner's
    /// pump and blocks until it has exited (the camera got its `EndLiveView`).
    /// No-op when idle or when the owner has no session.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionStopLiveView")
    public func swiftCoreSessionStopLiveView(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) {
        facadeSessions.session(for: Int64(owner))?.stopLiveView()
    }

    /// `NikonNative.sessionRecordRefusal(connectionOwner): String?`: why the camera refused that
    /// owner's last record start, as Swift `RecordBlock` case names joined by commas (`none`
    /// after an accepted start); nil without a session. Kotlin maps the names, never Nikon bits.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionRecordRefusal")
    public func swiftCoreSessionRecordRefusal(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jstring? {
        guard let session = facadeSessions.session(for: Int64(owner)) else { return nil }
        return javaString(
            env, AndroidCameraPropertyReadbackWire.recordBlocksWire(session.lastRecordRefusal))
    }

    /// `NikonNative.sessionSetRecording(connectionOwner, recording): Int`: sends
    /// Nikon's `StartMovieRecInCard` / `EndMovieRec` through that owner's
    /// session. The session transaction lock serializes this with live view;
    /// Kotlin invokes the blocking JNI call from `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionSetRecording")
    public func swiftCoreSessionSetRecording(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, recording: jboolean
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            return RecordingCommandResult.noSession.rawValue
        }
        do {
            if recording != 0 {
                try session.startRecording()
            } else {
                try session.stopRecording()
            }
            return RecordingCommandResult.accepted.rawValue
        } catch let error as PTPIPClientSessionError {
            switch error {
            case .mediaModeActive, .mediaModeRequired:
                return RecordingCommandResult.mediaBusy.rawValue
            case .operationRejected:
                return RecordingCommandResult.rejected.rawValue
            default:
                return RecordingCommandResult.transportFailed.rawValue
            }
        } catch {
            return RecordingCommandResult.transportFailed.rawValue
        }
    }

    /// Delivers one JPEG frame to the Kotlin listener from the pump thread.
    /// Attaches the thread on every call (idempotent and cheap when already
    /// attached); the matching single detach happens in `finishLiveFrameStream`.
    /// Clears any pending Java exception so the NEXT JNI call on this thread is legal. A failed
    /// allocation (OOM) or a throwing Kotlin callback leaves the exception pending, and ART
    /// aborts the whole process on the following JNI call ("JNI DETECTED ERROR IN APPLICATION")
    ///; at 60 frames/second that turns one dropped frame into a crash.
    private func clearPendingJavaException(_ env: UnsafeMutablePointer<JNIEnv?>) {
        let fns = table(env)
        if fns.ExceptionCheck!(env) != 0 {
            fns.ExceptionClear!(env)
        }
    }

    private func pushLiveFrame(
        _ handle: LiveFrameListenerHandle, jpeg: Data, timestampNanos: Int64,
        isRecording reportedRecording: Bool?, audio: LiveAudioMeterWire, focus: LiveViewFocusWire,
        level: LiveViewLevelWire, timecode reportedTimecode: Timecode?, rotation: jint,
        remainingRecordTime: Duration? = nil
    ) {
        // A Gen-1 header carries neither: the listener hears so before the frame, whose
        // placeholders it then ignores.
        let isRecording = reportedRecording ?? false
        let timecode =
            reportedTimecode ?? Timecode(on: false, hour: 0, minute: 0, second: 0, frame: 0)
        // SAFETY: JavaVM handle and invoke table are JVM-provided and non-nil.
        let invoke = handle.vm.pointee!.pointee
        var envOut: UnsafeMutablePointer<JNIEnv?>?
        guard invoke.AttachCurrentThread!(handle.vm, &envOut, nil) == JNI_OK,
            let env = envOut
        else { return }
        let fns = table(env)
        if let onLevelValidity = handle.onLevelValidity {
            var validity = [jvalue(z: level.hasPitch ? 1 : 0), jvalue(z: level.hasYaw ? 1 : 0)]
            fns.CallVoidMethodA!(env, handle.listener, onLevelValidity, &validity)
            clearPendingJavaException(env)
        }
        if let onHeaderValidity = handle.onHeaderValidity {
            var validity = [
                jvalue(z: reportedRecording != nil ? 1 : 0),
                jvalue(z: reportedTimecode != nil ? 1 : 0),
            ]
            fns.CallVoidMethodA!(env, handle.listener, onHeaderValidity, &validity)
            clearPendingJavaException(env)
        }
        if let onRecordRemaining = handle.onRecordRemaining {
            let milliseconds = remainingRecordTime.map { duration -> Int64 in
                let parts = duration.components
                return parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000
            }
            var remaining = [jvalue(j: jlong(milliseconds ?? -1))]
            fns.CallVoidMethodA!(env, handle.listener, onRecordRemaining, &remaining)
            clearPendingJavaException(env)
        }
        guard let array = fns.NewByteArray!(env, jsize(jpeg.count)) else {
            clearPendingJavaException(env)
            return
        }
        jpeg.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            fns.SetByteArrayRegion!(
                env, array, 0, jsize(jpeg.count),
                base.assumingMemoryBound(to: jbyte.self))
        }
        // JNI receives this buffer as `inout`, so it must remain mutable even
        // though the metadata path only copies it into a larger argument list.
        var legacyArgs = [
            jvalue(l: array), jvalue(j: timestampNanos),
            jvalue(z: isRecording ? 1 : 0),
            jvalue(d: audio.leftLevelDB), jvalue(d: audio.leftPeakDB),
            jvalue(d: audio.rightLevelDB), jvalue(d: audio.rightPeakDB),
            jvalue(z: audio.hasLevels ? 1 : 0),
        ]
        guard case .legacy = handle.callback else {
            guard let boxes = javaIntArray(env, focus.boxes) else {
                clearPendingJavaException(env)
                fns.DeleteLocalRef!(env, array)
                return
            }
            let metadataArgs =
                legacyArgs + [
                    jvalue(z: focus.hasFocus ? 1 : 0),
                    jvalue(i: focus.coordinateWidth), jvalue(i: focus.coordinateHeight),
                    jvalue(i: focus.result),
                    jvalue(z: focus.subjectDetectionActive ? 1 : 0),
                    jvalue(z: focus.trackingAFActive ? 1 : 0),
                    jvalue(i: focus.selectedBoxIndex), jvalue(l: boxes),
                    jvalue(z: level.hasLevel ? 1 : 0),
                    jvalue(d: level.rollDegrees), jvalue(d: level.pitchDegrees),
                    jvalue(d: level.yawDegrees),
                ]
            let timecodeArgs = [
                jvalue(z: timecode.on ? 1 : 0),
                jvalue(i: jint(timecode.hour)), jvalue(i: jint(timecode.minute)),
                jvalue(i: jint(timecode.second)), jvalue(i: jint(timecode.frame)),
            ]
            switch handle.callback {
            case .legacy:
                break
            case .metadata:
                var arguments = metadataArgs
                fns.CallVoidMethodA!(env, handle.listener, handle.onFrame, &arguments)
            case .fullMetadata:
                var arguments = metadataArgs + timecodeArgs
                fns.CallVoidMethodA!(env, handle.listener, handle.onFrame, &arguments)
            case .rotation:
                var arguments = metadataArgs + timecodeArgs + [jvalue(i: rotation)]
                fns.CallVoidMethodA!(env, handle.listener, handle.onFrame, &arguments)
            }
            clearPendingJavaException(env)
            fns.DeleteLocalRef!(env, boxes)
            fns.DeleteLocalRef!(env, array)
            return
        }
        fns.CallVoidMethodA!(env, handle.listener, handle.onFrame, &legacyArgs)
        clearPendingJavaException(env)
        fns.DeleteLocalRef!(env, array)
    }

    /// Terminal upcall from the pump thread: report the end, release the
    /// listener, and detach the (Swift-owned) thread from the JVM.
    private func finishLiveFrameStream(_ handle: LiveFrameListenerHandle) {
        // SAFETY: JavaVM handle and invoke table are JVM-provided and non-nil.
        let invoke = handle.vm.pointee!.pointee
        var envOut: UnsafeMutablePointer<JNIEnv?>?
        guard invoke.AttachCurrentThread!(handle.vm, &envOut, nil) == JNI_OK,
            let env = envOut
        else { return }
        let fns = table(env)
        var noArguments = jvalue()
        fns.CallVoidMethodA!(env, handle.listener, handle.onEnded, &noArguments)
        fns.DeleteGlobalRef!(env, handle.listener)
        _ = invoke.DetachCurrentThread!(handle.vm)
    }

    // MARK: - Media browse (OPE-34)

    /// `NikonNative.sessionBeginMediaBrowse(): String?`; refreshes authoritative
    /// card capacity before media ownership, snapshots every usable card's
    /// object handles, and returns one versioned cursor/readback record. A newer
    /// call cancels the prior cursor before taking its snapshot. Null means the
    /// session is disconnected or the snapshot failed. Blocking; call from IO.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionBeginMediaBrowse")
    public func swiftCoreSessionBeginMediaBrowse(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jstring? {
        guard let session = facadeSessions.session(for: Int64(owner)) else { return nil }
        let preparation = session.enterMediaModeForBrowse()
        let cursor: Int64
        do {
            guard let reserved = try MediaBrowseCursorRegistry.shared.begin(session: session) else {
                // A newer concurrent begin owns the reservation and media mode.
                return nil
            }
            cursor = reserved
        } catch {
            // This begin claimed media mode but produced no cursor. Do not
            // strand monitor commands behind a failed storage/handle snapshot.
            session.exitMediaMode(ifOwnedBy: preparation.ownershipGeneration)
            return nil
        }
        return javaString(
            env, MediaBrowseStartWire.encode(cursor: cursor, readback: preparation.readback))
    }

    /// `NikonNative.sessionNextMediaBrowsePage(cursor, maxObjects): String?`;
    /// advances one cursor by a bounded number of `GetObjectInfo` commands and
    /// returns `MediaBrowsePageWire`. Null means invalidated, cancelled, or
    /// failed. Blocking; call from IO.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionNextMediaBrowsePage")
    public func swiftCoreSessionNextMediaBrowsePage(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, cursor: jlong,
        maxObjects: jint
    ) -> jstring? {
        guard cursor > 0,
            let page = try? MediaBrowseCursorRegistry.shared.next(
                handle: Int64(cursor), maxObjects: Int(maxObjects))
        else { return nil }
        return javaString(env, MediaBrowsePageWire.encode(page))
    }

    /// `NikonNative.sessionCancelMediaBrowse(cursor)`; invalidates one opaque
    /// cursor. Safe after completion and from cancellation cleanup.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionCancelMediaBrowse")
    public func swiftCoreSessionCancelMediaBrowse(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, cursor: jlong
    ) {
        MediaBrowseCursorRegistry.shared.cancel(handle: Int64(cursor))
    }

    /// `NikonNative.sessionSeedStillReviewBaseline(): Int`; snapshots the
    /// card's object-handle sets as the instant-review diff baseline. 0 on
    /// success.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionSeedStillReviewBaseline")
    public func swiftCoreSessionSeedStillReviewBaseline(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)) else { return -1 }
        do {
            try session.seedStillReviewBaseline()
            return 0
        } catch {
            return -2
        }
    }

    /// `NikonNative.sessionResolveNewestStillHandle(): Int`; the just-captured
    /// still's handle (an `ObjectAdded` handle, else the post-capture
    /// baseline diff; JPEG/HEIF over NEF within one shot), or 0 when the
    /// card hasn't listed it yet (caller retries).
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionResolveNewestStillHandle")
    public func swiftCoreSessionResolveNewestStillHandle(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)),
            let handle = try? session.resolveNewestStillHandle()
        else { return 0 }
        return jint(bitPattern: UInt32(handle))
    }

    /// `NikonNative.sessionStillImage(handle): ByteArray?`; the review's sharp
    /// image: the whole JPEG/HEIF, or a NEF's largest embedded JPEG preview,
    /// streamed in 1 MB chunks between live-view frames. Null when cancelled
    /// or unavailable. Blocking; Kotlin calls it from `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionStillImage")
    public func swiftCoreSessionStillImage(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, handle: jint
    ) -> jbyteArray? {
        guard let session = facadeSessions.session(for: Int64(owner)),
            let image = session.stillReviewImage(handle: UInt32(bitPattern: handle))
        else { return nil }
        let fns = table(env)
        guard let array = fns.NewByteArray!(env, jsize(image.count)) else { return nil }
        image.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            fns.SetByteArrayRegion!(
                env, array, 0, jsize(image.count),
                base.assumingMemoryBound(to: jbyte.self))
        }
        return array
    }

    /// `NikonNative.sessionCancelStillImage()`; aborts an in-flight review
    /// fetch at its next chunk boundary.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionCancelStillImage")
    public func swiftCoreSessionCancelStillImage(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) {
        facadeSessions.session(for: Int64(owner))?.cancelStillReviewFetch()
    }

    /// `NikonNative.sessionThumbnail(handle): ByteArray?`; the camera's
    /// embedded thumbnail JPEG for one object (`GetThumb`). Null when
    /// disconnected, rejected, or the object has no thumbnail. Blocking;
    /// Kotlin calls it from `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionThumbnail")
    public func swiftCoreSessionThumbnail(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, handle: jint
    ) -> jbyteArray? {
        guard let session = facadeSessions.session(for: Int64(owner)),
            let jpeg = try? session.thumbnail(handle: UInt32(bitPattern: handle))
        else { return nil }
        return thumbnailByteArray(env, jpeg)
    }

    /// `NikonNative.sessionUprightThumbnail(handle, filename): ByteArray?`; the
    /// camera's thumbnail JPEG tagged with the still's own EXIF orientation, so
    /// a portrait shot draws upright (`GetThumb`, then one small head read of a
    /// JPEG or RAW still). Null when disconnected, rejected, or the object has
    /// no thumbnail. Blocking; Kotlin calls it from `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionUprightThumbnail")
    public func swiftCoreSessionUprightThumbnail(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, handle: jint,
        filename: jstring?
    ) -> jbyteArray? {
        guard let session = facadeSessions.session(for: Int64(owner)),
            let filename = swiftString(env, filename),
            let jpeg = try? session.uprightThumbnail(
                handle: UInt32(bitPattern: handle), filename: filename)
        else { return nil }
        return thumbnailByteArray(env, jpeg)
    }

    private func thumbnailByteArray(_ env: UnsafeMutablePointer<JNIEnv?>, _ jpeg: Data)
        -> jbyteArray?
    {
        let fns = table(env)
        guard let array = fns.NewByteArray!(env, jsize(jpeg.count)) else { return nil }
        jpeg.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            fns.SetByteArrayRegion!(
                env, array, 0, jsize(jpeg.count),
                base.assumingMemoryBound(to: jbyte.self))
        }
        return array
    }

    /// `NikonNative.sessionDeleteObject(handle): Boolean`; deletes one object
    /// from the camera card. Protected objects are refused by the body.
    /// Blocking; Kotlin calls it from `Dispatchers.IO`. [verify-on-HW]
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionDeleteObject")
    public func swiftCoreSessionDeleteObject(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, handle: jint
    ) -> jboolean {
        guard let session = facadeSessions.session(for: Int64(owner)),
            (try? session.deleteObject(handle: UInt32(bitPattern: handle))) != nil
        else { return 0 }
        return 1
    }

    /// `NikonNative.sessionObjectRating(handle): Int`; one object's star rating
    /// as 0–5 stars, or -1 when unreadable (RAW stills don't carry the
    /// property). Blocking; Kotlin calls it from `Dispatchers.IO`.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionObjectRating")
    public func swiftCoreSessionObjectRating(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, handle: jint
    ) -> jint {
        guard let session = facadeSessions.session(for: Int64(owner)),
            let value = try? session.objectRating(handle: UInt32(bitPattern: handle))
        else { return -1 }
        return jint(StillCapturePolicy.stars(fromRatingValue: value))
    }

    /// `NikonNative.sessionSetObjectRating(handle, stars): Int`; writes a 0–5
    /// star rating and confirms with a readback (the body rounds off-step
    /// values down). Returns the confirmed star count (0–5); `-1` when the
    /// write can't be attempted (no session / bad input) or a non-response
    /// failure; or the NEGATED raw PTP response code (e.g. `-0x200F` for a
    /// state-based Access Denied) when the body refuses the write, so the
    /// caller can name the refusal instead of rolling back silently.
    /// Blocking; Kotlin calls it from `Dispatchers.IO`. [verify-on-HW]
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionSetObjectRating")
    public func swiftCoreSessionSetObjectRating(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong, handle: jint,
        stars: jint
    ) -> jint {
        guard (0...5).contains(stars),
            let session = facadeSessions.session(for: Int64(owner))
        else { return -1 }
        let objectHandle = UInt32(bitPattern: handle)
        do {
            try session.setObjectRating(
                handle: objectHandle,
                value: StillCapturePolicy.ratingValue(forStars: Int(stars)))
        } catch PTPIPClientSessionError.operationRejected(_, let response) {
            // A refusal carries the wire code; negate it so the sign distinguishes it from a
            // confirmed 0–5 star count. The bridge already maps every negative to `null`.
            return -jint(response.rawValue)
        } catch {
            return -1
        }
        // Write accepted; confirm by readback, falling back to the requested count.
        guard let confirmed = try? session.objectRating(handle: objectHandle) else { return stars }
        return jint(StillCapturePolicy.stars(fromRatingValue: confirmed))
    }

    /// `NikonNative.sessionExitMediaMode()`; stops any payload transfer, then
    /// releases media ownership so the monitor may restart live view.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionExitMediaMode")
    public func swiftCoreSessionExitMediaMode(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) {
        guard let session = facadeSessions.session(for: Int64(owner)) else { return }
        MediaBrowseCursorRegistry.shared.cancel(session: session)
        session.exitMediaMode()
    }

    /// `NikonNative.sessionResolveMediaSize(handle, reportedSize): Long`;
    /// authoritative object length for cache creation, including Nikon's
    /// 64-bit query when ObjectInfo carried the UINT32 sentinel.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionResolveMediaSize")
    public func swiftCoreSessionResolveMediaSize(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong,
        handle: jint, reportedSize: jlong
    ) -> jlong {
        guard reportedSize >= 0, let session = facadeSessions.session(for: Int64(owner)),
            let size = try? session.resolvedObjectSize(
                handle: UInt32(bitPattern: handle), reportedSize: UInt64(reportedSize)),
            size <= UInt64(Int64.max)
        else { return -1 }
        return Int64(size)
    }

    // MARK: - Media transfer (OPE-34 playback)

    /// Kotlin-side `MediaTransferListener`, retained across the Swift pump
    /// thread with JNI global references and process-wide method IDs.
    private struct MediaTransferListenerHandle: @unchecked Sendable {
        let vm: UnsafeMutablePointer<JavaVM?>
        let listener: jobject
        let onStarted: jmethodID
        let onChunk: jmethodID
        let onCompleted: jmethodID
        let onStopped: jmethodID
        let onFailed: jmethodID
    }

    /// `NikonNative.sessionStartMediaTransfer(...)`; validates/resolves the
    /// object on the caller's IO thread, then the facade pump pushes ordered
    /// cache chunks from one Swift-owned thread.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionStartMediaTransfer")
    public func swiftCoreSessionStartMediaTransfer(
        env: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong,
        handle: jint, reportedSize: jlong, resumeOffset: jlong, listener: jobject?
    ) {
        let fns = table(env)
        var vm: UnsafeMutablePointer<JavaVM?>?
        guard fns.GetJavaVM!(env, &vm) == JNI_OK, let vm else { return }
        guard let listener, let global = fns.NewGlobalRef!(env, listener) else { return }
        guard let cls = fns.GetObjectClass!(env, global),
            let onStarted = optionalInstanceMethod(env, cls, "onStarted", "(J)V"),
            let onChunk = optionalInstanceMethod(env, cls, "onChunk", "(J[B)Z"),
            let onCompleted = optionalInstanceMethod(env, cls, "onCompleted", "(J)V"),
            let onStopped = optionalInstanceMethod(env, cls, "onStopped", "(J)V"),
            let onFailed = optionalInstanceMethod(
                env, cls, "onFailed", "(Ljava/lang/String;)V")
        else {
            fns.ExceptionClear!(env)
            fns.DeleteGlobalRef!(env, global)
            return
        }
        let listenerHandle = MediaTransferListenerHandle(
            vm: vm, listener: global, onStarted: onStarted, onChunk: onChunk,
            onCompleted: onCompleted, onStopped: onStopped, onFailed: onFailed)

        func failOnCallerThread(_ message: String) {
            let value = javaString(env, message)
            var args = [jvalue(l: value)]
            fns.CallVoidMethodA!(env, global, onFailed, &args)
            if let value { fns.DeleteLocalRef!(env, value) }
            fns.DeleteGlobalRef!(env, global)
        }

        guard reportedSize >= 0, resumeOffset >= 0 else {
            failOnCallerThread("Camera-media offsets must not be negative.")
            return
        }
        guard let session = facadeSessions.session(for: Int64(owner)) else {
            failOnCallerThread("Not connected to a camera.")
            return
        }

        do {
            try session.startMediaTransfer(
                handle: UInt32(bitPattern: handle),
                reportedSize: UInt64(reportedSize),
                resumeOffset: UInt64(resumeOffset),
                onStarted: { pushMediaStarted(listenerHandle, totalBytes: $0) },
                onChunk: { pushMediaChunk(listenerHandle, offset: $0, data: $1) },
                onCompleted: {
                    finishMediaTransfer(
                        listenerHandle, method: listenerHandle.onCompleted, value: $0)
                },
                onStopped: {
                    finishMediaTransfer(
                        listenerHandle, method: listenerHandle.onStopped, value: $0)
                },
                onFailed: { finishMediaTransfer(listenerHandle, message: $0) })
        } catch {
            failOnCallerThread(error.localizedDescription)
        }
    }

    /// `NikonNative.sessionStopMediaTransfer()`; joins the progressive object
    /// pump after its terminal callback.
    @_cdecl("Java_com_opencapture_opencine_nikon_NikonNative_sessionStopMediaTransfer")
    public func swiftCoreSessionStopMediaTransfer(
        env _: UnsafeMutablePointer<JNIEnv?>, this _: jobject?, owner: jlong
    ) {
        facadeSessions.session(for: Int64(owner))?.stopMediaTransfer()
    }

    private func mediaTransferEnvironment(
        _ handle: MediaTransferListenerHandle
    ) -> UnsafeMutablePointer<JNIEnv?>? {
        // SAFETY: JavaVM handle and invoke table are JVM-provided and non-nil.
        let invoke = handle.vm.pointee!.pointee
        var environment: UnsafeMutablePointer<JNIEnv?>?
        guard invoke.AttachCurrentThread!(handle.vm, &environment, nil) == JNI_OK else {
            return nil
        }
        return environment
    }

    private func pushMediaStarted(
        _ handle: MediaTransferListenerHandle, totalBytes: UInt64
    ) {
        guard let env = mediaTransferEnvironment(handle) else { return }
        var args = [jvalue(j: Int64(bitPattern: totalBytes))]
        table(env).CallVoidMethodA!(env, handle.listener, handle.onStarted, &args)
    }

    private func pushMediaChunk(
        _ handle: MediaTransferListenerHandle, offset: UInt64, data: Data
    ) -> Bool {
        guard let env = mediaTransferEnvironment(handle) else { return false }
        let fns = table(env)
        guard let array = fns.NewByteArray!(env, jsize(data.count)) else { return false }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            fns.SetByteArrayRegion!(
                env, array, 0, jsize(data.count),
                base.assumingMemoryBound(to: jbyte.self))
        }
        var args = [jvalue(j: Int64(bitPattern: offset)), jvalue(l: array)]
        let accepted = fns.CallBooleanMethodA!(env, handle.listener, handle.onChunk, &args)
        fns.DeleteLocalRef!(env, array)
        return accepted != 0
    }

    private func finishMediaTransfer(
        _ handle: MediaTransferListenerHandle, method: jmethodID, value: UInt64
    ) {
        guard let env = mediaTransferEnvironment(handle) else { return }
        let fns = table(env)
        var args = [jvalue(j: Int64(bitPattern: value))]
        fns.CallVoidMethodA!(env, handle.listener, method, &args)
        fns.DeleteGlobalRef!(env, handle.listener)
        // SAFETY: this terminal callback runs on the Swift-owned pump thread.
        _ = handle.vm.pointee!.pointee.DetachCurrentThread!(handle.vm)
    }

    private func finishMediaTransfer(
        _ handle: MediaTransferListenerHandle, message: String
    ) {
        guard let env = mediaTransferEnvironment(handle) else { return }
        let fns = table(env)
        let value = javaString(env, message)
        var args = [jvalue(l: value)]
        fns.CallVoidMethodA!(env, handle.listener, handle.onFailed, &args)
        if let value { fns.DeleteLocalRef!(env, value) }
        fns.DeleteGlobalRef!(env, handle.listener)
        // SAFETY: this terminal callback runs on the Swift-owned pump thread.
        _ = handle.vm.pointee!.pointee.DetachCurrentThread!(handle.vm)
    }

#endif
