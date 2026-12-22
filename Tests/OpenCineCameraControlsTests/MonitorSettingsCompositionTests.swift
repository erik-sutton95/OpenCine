#if os(iOS)
import MonitorPresentation
@testable import MonitorUI
import OpenCineAppKit
import OpenCineAppKitApple
import OpenCineApple
import OpenCineCore
import OpenCineHostedAccessibility
import OpenCineMedia
import SwiftUI
import XCTest

@testable import OpenCineCameraControls

/// A2-35: every settings call form reaches one typed configuration, and the one body draws exactly
/// its `tabs(library:)` and `rows(_:library:)`. The published forms, the typed form and the shared
/// scene's form give the same tabs and rows for the same values, and an absent optional domain
/// leaves its rows (and an empty tab) out instead of an empty flag. The apps' hosted tests render
/// the page. SIMULATED stores in a private defaults suite; no camera.
@MainActor
final class MonitorSettingsCompositionTests: XCTestCase {
    private final class SimulatedLooks: MonitorLookProvider {
        var selection: Int { 0 }
        var cube: CubeLUT? { nil }
        var transfer: MonitorTransfer { .rec709 }
        var referenceClipByte: Int { 255 }
        func lutExposureTransfer(for transfer: MonitorTransfer) -> MonitorTransfer { transfer }
    }
    private typealias Screen = MonitorOperatorSettingsScreen<String, SimulatedLooks>
    private typealias Configuration = MonitorOperatorSettingsConfiguration<SimulatedLooks>

    private var storageName = ""
    private var storage: UserDefaults!
    private var stores: AssistPanelStores!
    private var assist: MonitorAssistState<SimulatedLooks>!
    private var preferences: MonitorOperatorPreferences!
    private var display: MonitorDisplayPreferences!
    private var shell: ShellModel!
    private var session: MonitorOperatorSessionModel<SimulatedLooks>!
    private var flag = false

    override func setUp() async throws {
        storageName = "SIMULATED.settings-composition." + UUID().uuidString
        storage = try XCTUnwrap(UserDefaults(suiteName: storageName))
        stores = AssistPanelStores(storage: storage, namespace: "SIMULATED.settings")
        assist = MonitorAssistState(looks: SimulatedLooks(), storage: storage,
            keys: .init(assist: "assist", cleanPins: "pins", playback: "playback"), cleanPinCases: [])
        preferences = MonitorOperatorPreferences(storage: storage, keys: .init(keepScreenAwake: "awake",
            hdrDisplay: "hdr", recordConfirmation: "confirm", haptics: "haptics", cacheOriginals: "originals"))
        display = MonitorDisplayPreferences(storage: storage, keys: .init(live: "live", clean: "clean"))
        var document: Data?
        shell = ShellModel(cameras: CamerasModel(integrations: [], store: SavedCamerasStore(document: StoredData(
            read: { document }, write: { document = $0 }))))
        session = MonitorOperatorSessionModel(shell: shell, assist: assist, display: display)
    }

    override func tearDown() async throws {
        storage.removePersistentDomain(forName: storageName)
    }

    // MARK: Fixture values every form receives

    private var binding: Binding<Bool> { Binding(get: { self.flag }, set: { self.flag = $0 }) }
    private var link: MonitorSettingsLinkSource {
        .init(transport: "SIMULATED transport", transportHelp: "SIMULATED transport help", phase: "SIMULATED phase",
            phaseHelp: "SIMULATED phase help", network: "SIMULATED network", networkHelp: "SIMULATED network help",
            signalBars: 3, saved: [], savedHelp: "SIMULATED saved help")
    }
    private var support: MonitorSettingsSupportSource {
        .init(report: {}, actions: [MonitorSupportAction(id: "support.diagnostics", title: "Diagnostics",
            actionTitle: "Share", accessibilityLabel: "Share Diagnostics", action: {})])
    }
    private var information: MonitorSettingsAppInformation {
        .init(theme: "SIMULATED theme", protocolName: "SIMULATED protocol", version: "1 (1)",
            themeHelp: "SIMULATED", protocolHelp: "SIMULATED", versionHelp: "SIMULATED")
    }

    private func published(borrowed: Bool, support: MonitorSettingsSupportSource? = nil,
        information: MonitorSettingsAppInformation? = nil, hdr: Bool = true,
        gyro: MonitorSettingsGyroSource? = nil) -> Configuration {
        if !borrowed {
            return .init(safeArea: EdgeInsets(), phase: "SIMULATED phase", isLive: false, sharingSubtitle: "SIMULATED",
                close: {}, disconnect: {}, feedback: {}, link: link, support: support, information: information,
                recordConfirmation: binding, haptics: binding, keepAwake: binding, hdrDisplay: binding,
                cacheOriginals: binding, hapticsHelp: "SIMULATED haptics", keepAwakeHelp: "SIMULATED awake",
                hdrHelp: "SIMULATED hdr", cacheHelp: "SIMULATED cache", clearHelp: "SIMULATED clear",
                exposureHelp: "SIMULATED exposure", availableDisplay: MonitorSettingsDisplaySource.commonSections,
                assist: assist, stores: stores, falseColorLooks: .signal, palette: MonitorDefaultLivePalette.self,
                operatorHaptics: OperatorHaptics(isEnabled: { false }), transfer: .rec709, clipByte: 255,
                lookLabel: "SIMULATED look", gyro: gyro)
        }
        return .init(borrowedSafeArea: EdgeInsets(), phase: "SIMULATED phase", isLive: false,
            sharingSubtitle: "SIMULATED", close: {}, disconnect: {}, feedback: {}, link: link,
            support: support, information: information,
            recordConfirmation: binding, haptics: binding, keepAwake: binding,
            hdrDisplay: hdr ? binding : nil, hapticsHelp: "SIMULATED haptics", keepAwakeHelp: "SIMULATED awake",
            hdrHelp: "SIMULATED hdr", cacheHelp: "SIMULATED cache", clearHelp: "SIMULATED clear",
            exposureHelp: "SIMULATED exposure",
            assist: assist, stores: stores, falseColorLooks: .signal, palette: MonitorDefaultLivePalette.self,
            operatorHaptics: OperatorHaptics(isEnabled: { false }), transfer: .rec709, clipByte: 255,
            lookLabel: "SIMULATED look", gyro: gyro)
    }

    private func typed(support: MonitorSettingsSupportSource?, information: MonitorSettingsAppInformation?,
        input: MonitorSettingsInputSource? = nil, gyro: MonitorSettingsGyroSource? = nil) -> Configuration {
        .init(safeArea: EdgeInsets(), phase: "SIMULATED phase", isLive: false, sharingSubtitle: "SIMULATED",
            close: {}, disconnect: {}, feedback: {}, link: link,
            assist: .init(state: assist, stores: stores, falseColorLooks: .signal, palette: MonitorDefaultLivePalette.self,
                haptics: OperatorHaptics(isEnabled: { false }), transfer: .rec709, clipByte: 255,
                exposureHelp: "SIMULATED exposure", lookLabel: "SIMULATED look"),
            controls: .init(recordConfirmation: binding, haptics: .init(value: binding, help: "SIMULATED haptics"),
                keepAwake: .init(value: binding, help: "SIMULATED awake"), input: input),
            display: .init(hdr: .init(value: binding, help: "SIMULATED hdr")),
            support: support, information: information, gyro: gyro)
    }

    private func signature(_ configuration: Configuration, library: Bool = false) -> [[MonitorSettingsRow]] {
        MonitorSettingsTab.allCases.map { configuration.rows($0, library: library) }
    }

    // MARK: Contracts

    func testEveryPublishedFormGivesTheTypedFormsTabsRowsAndHelp() {
        let typed = typed(support: support, information: information)
        for published in [published(borrowed: false, support: support, information: information),
            published(borrowed: true, support: support, information: information)] {
            XCTAssertEqual(signature(published), signature(typed))
            XCTAssertEqual(published.tabs(library: false), typed.tabs(library: false))
            XCTAssertEqual(published.controls.haptics.help, typed.controls.haptics.help)
            XCTAssertEqual(published.controls.keepAwake.help, typed.controls.keepAwake.help)
            XCTAssertEqual(published.display.hdr?.help, typed.display.hdr?.help)
            XCTAssertEqual(published.display.sections, typed.display.sections)
            XCTAssertEqual(published.assistSource.exposureHelp, typed.assistSource.exposureHelp)
        }
        XCTAssertEqual(typed.rows(.system, library: false), [.support, .information],
            "No legal pages or links: no empty Project & Legal card")
    }

    func testTeleprompterSettingsFollowTheReaderSuppliedToTheLiveAssists() {
        XCTAssertFalse(published(borrowed: false).rows(.controls, library: false).contains(.teleprompter))
        let reader = MonitorTeleprompterModel(
            defaults: storage, keyPrefix: "test.", scriptFile: URL.temporaryDirectory.appendingPathComponent(storageName)
        ) { _ in throw CancellationError() }
        assist = MonitorAssistState(looks: SimulatedLooks(), storage: storage,
            keys: .init(assist: "assist", cleanPins: "pins", playback: "playback"),
            cleanPinCases: MonitorAssistSelection.cleanPinCases, teleprompter: reader)
        for configuration in [typed(support: nil, information: nil), published(borrowed: true), published(borrowed: false)] {
            XCTAssertTrue(configuration.rows(.controls, library: false).contains(.teleprompter))
        }
    }

    func testGyroRowsAreOptionalAndKeepLogsReachableInEveryCallForm() {
        let gyro = MonitorSettingsGyroSource(enabled: binding, status: "SIMULATED", available: false,
            openLogs: {}, mountName: "SIMULATED mount", configureMount: {})
        for configuration in [typed(support: nil, information: nil), published(borrowed: true), published(borrowed: false)] {
            XCTAssertNil(configuration.gyro)
            XCTAssertFalse(configuration.rows(.controls, library: false).contains(.gyro))
            XCTAssertFalse(configuration.rows(.storage, library: false).contains(.gyroLogs))
        }
        for configuration in [typed(support: nil, information: nil, gyro: gyro),
            published(borrowed: true, gyro: gyro), published(borrowed: false, gyro: gyro)] {
            XCTAssertEqual(configuration.rows(.controls, library: false).first, .gyro)
            XCTAssertEqual(configuration.rows(.storage, library: false), [.gyroLogs])
            XCTAssertTrue(configuration.tabs(library: false).contains(.storage))
            XCTAssertEqual(configuration.gyro?.available, false,
                "An unavailable phone sensor still allows previously saved logs to open")
        }
    }

    /// #440: Show RAW Video follows the cache on the Storage tab only where the host supplies it.
    func testShowRawVideoRowIsOptionalAndFollowsTheStorageRows() {
        let gyro = MonitorSettingsGyroSource(enabled: binding, status: "SIMULATED", available: false,
            openLogs: {}, mountName: "SIMULATED mount", configureMount: {})
        let raw = MonitorSettingsToggle(value: binding, help: MonitorSettingsToggle.rawVideoHelp)
        for configuration in [typed(support: nil, information: nil, gyro: gyro), published(borrowed: true, gyro: gyro)] {
            XCTAssertFalse(configuration.rows(.storage, library: false).contains(.rawVideo))
            XCTAssertEqual(configuration.withRawVideo(raw).rows(.storage, library: false), [.gyroLogs, .rawVideo])
            XCTAssertFalse(configuration.withRawVideo(nil).rows(.storage, library: false).contains(.rawVideo))
        }
        XCTAssertTrue(MonitorSettingsToggle.rawVideoHelp.contains("N-RAW and R3D masters whose proxy"))
    }

    /// Camera presets lead the Controls tab only where the host supplies them, in every call form.
    func testCameraPresetsRowIsOptionalAndLeadsTheControlsTab() {
        let presets = CameraSettingsPresetsModel(store: CameraSettingsPresetStore(storage: storage), shell: shell)
        for configuration in [typed(support: nil, information: nil), published(borrowed: true), published(borrowed: false),
            Screen(shell: shell, brand: "SIMULATED", preferences: preferences, display: display, assist: assist,
                library: nil).sceneConfiguration(safeArea: EdgeInsets())] {
            XCTAssertFalse(configuration.rows(.controls, library: false).contains(.cameraPresets))
            XCTAssertEqual(configuration.withCameraPresets(presets).rows(.controls, library: false).first, .cameraPresets)
        }
        let scene = Screen(shell: shell, brand: "SIMULATED", preferences: preferences, display: display, assist: assist,
            library: nil, cameraPresets: presets).sceneConfiguration(safeArea: EdgeInsets())
        XCTAssertEqual(scene.rows(.controls, library: false), [.cameraPresets, .safety])
        XCTAssertNil(presets.scope, "No camera connected: the card asks for one instead of listing presets")
    }

    func testVoiceControlCardIsOptInAndUsesHostPreferences() {
        let configuration = typed(support: nil, information: nil)
        let preferences = MonitorVoicePreferences(storage: storage)
        XCTAssertFalse(configuration.rows(.controls, library: false).contains(.voiceControl))
        let standard = configuration.withVoiceControl(preferences)
        XCTAssertEqual(standard.rows(.controls, library: false), [.voiceControl, .safety])
        XCTAssertTrue(standard.voiceControl === preferences)
        XCTAssertFalse(standard.withVoiceControl(nil).rows(.controls, library: false).contains(.voiceControl))
    }

    func testVoiceShortcutScrollsPastPresetsEvenWithAllActionsOff() async {
        let voice = MonitorVoicePreferences(storage: storage)
        for action in MonitorVoiceAction.allCases { voice.setEnabled(false, for: action) }
        let presets = CameraSettingsPresetsModel(store: CameraSettingsPresetStore(storage: storage), shell: shell)
        let configuration = typed(support: nil, information: nil).withCameraPresets(presets).withVoiceControl(voice)
        session.settingsScrollOffsets = [.controls: 16, .storage: 60]
        session.requestVoiceSettings()
        let moved = expectation(description: "Voice card scrolls into view below camera presets")
        withObservationTracking { _ = session.settingsScrollOffsets } onChange: { moved.fulfill() }
        let screen = Screen(shell: shell, brand: "SIMULATED", preferences: preferences, display: display,
            assist: assist, library: nil, operatorSession: session, configuration: configuration)
        let controller = UIHostingController(rootView: screen.frame(width: 375, height: 330))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 330))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.layoutIfNeeded()
        await fulfillment(of: [moved], timeout: 5)
        XCTAssertGreaterThan(session.settingsScrollOffsets[.controls] ?? 0, 16)
        XCTAssertEqual(session.settingsScrollOffsets[.storage], 60)
        XCTAssertFalse(MonitorVoiceAction.allCases.contains(where: voice.isEnabled))
    }

    func testGyroCalibrateRowAppearsOnlyWhenProvided() {
        var started = 0
        let without = MonitorSettingsGyroSource(enabled: binding, status: "SIMULATED", openLogs: {})
        let with = MonitorSettingsGyroSource(
            enabled: binding, status: "SIMULATED", openLogs: {}, calibrate: { started += 1 })
        XCTAssertNil(without.calibrate)
        XCTAssertNil(without.mountName, "Presets are gone from the main form")
        XCTAssertNil(without.configureMount)
        XCTAssertNotNil(with.calibrate)
        with.calibrate?()
        XCTAssertEqual(started, 1)
        for source in [without, with] {
            for configuration in [typed(support: nil, information: nil, gyro: source),
                published(borrowed: true, gyro: source), published(borrowed: false, gyro: source)] {
                XCTAssertEqual(configuration.rows(.controls, library: false).first, .gyro)
                XCTAssertEqual(configuration.gyro?.calibrate != nil, source.calibrate != nil)
            }
        }
    }

    /// The card draws the Calibrate phone mount row only when the host provides the action.
    func testGyroCardRendersTheCalibrateRowOnlyWhenProvided() async throws {
        func labels(_ source: MonitorSettingsGyroSource) async -> [String] {
            let controller = UIHostingController(
                rootView: MonitorSettingsGyroCard(gyro: source, feedback: {}).frame(width: 393, height: 600))
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.frame = window.bounds
            defer { window.isHidden = true; window.rootViewController = nil }
            _ = await HostedAccessibility.awaitRuntime()
            try? await Task.sleep(for: .milliseconds(400))
            controller.view.layoutIfNeeded()
            return HostedAccessibility.leaves(in: controller.view).map { $0.accessibilityLabel ?? "" }
        }
        let without = await labels(MonitorSettingsGyroSource(enabled: binding, status: "SIMULATED", openLogs: {}))
        let with = await labels(MonitorSettingsGyroSource(
            enabled: binding, status: "SIMULATED", openLogs: {}, calibrate: {}))
        XCTAssertFalse(without.isEmpty, "The card renders")
        XCTAssertFalse(without.contains { $0.contains(GyroCopy.settingsCalibrate) })
        XCTAssertTrue(with.contains { $0.contains(GyroCopy.settingsCalibrate) }, "\(with)")
    }

    /// S13-001: the card reads System Default first, then each shipped language in its own name,
    /// and marks the saved choice selected.
    @MainActor func testLanguageCardReadsSystemDefaultFirstAndMarksTheChoice() async {
        let card = MonitorLanguageSettings(options: AppLanguageOptions.options(shipped: ["ja", "en", "de"]),
            selection: .language("de"), select: { _ in })
        let controller = UIHostingController(rootView: card.frame(width: 393, height: 600))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        defer { window.isHidden = true; window.rootViewController = nil }
        _ = await HostedAccessibility.awaitRuntime()
        try? await Task.sleep(for: .milliseconds(400))
        controller.view.layoutIfNeeded()
        let rows = HostedAccessibility.leaves(in: controller.view)
            .filter { (HostedAccessibility.identifier($0) ?? "").hasPrefix("monitor.settings.language.") }
        XCTAssertEqual(rows.map { $0.accessibilityLabel ?? "" }, ["System Default", "English", "Deutsch", "日本語"])
        XCTAssertEqual(rows.filter { $0.accessibilityTraits.contains(.selected) }.map { $0.accessibilityLabel ?? "" },
            ["Deutsch"])
    }

    /// S13-001: the Language card leads the System tab and alone keeps the tab.
    func testLanguageCardLeadsTheSystemTab() {
        let language = MonitorSettingsLanguageSource(options: AppLanguageOptions.options(shipped: ["en", "de"]),
            selection: .system, help: nil, select: { _ in })
        XCTAssertEqual(typed(support: support, information: information).withLanguage(language)
            .rows(.system, library: false), [.language, .support, .information])
        XCTAssertEqual(published(borrowed: true).withLanguage(language).tabs(library: false),
            [.link, .assist, .controls, .display, .system])
        XCTAssertEqual(published(borrowed: true).withLanguage(language).rows(.system, library: false), [.language])
    }

    func testAbsentDomainsLeaveTheirTabsOut() {
        XCTAssertEqual(published(borrowed: true).tabs(library: false), [.link, .assist, .controls, .display],
            "No sharing, cache, account, support or information: no Sharing, Storage or System tab")
        XCTAssertEqual(published(borrowed: true, information: information).tabs(library: false),
            [.link, .assist, .controls, .display, .system])
        XCTAssertEqual(published(borrowed: true, information: information).rows(.system, library: false), [.information])
        XCTAssertEqual(published(borrowed: false).tabs(library: true), [.link, .assist, .controls, .display, .storage],
            "The published originals-caching form keeps Storage over the screen's media library")
    }

    /// A2-32: Input & orientation is a row only when the host declares a capability, and the
    /// remote shutter and auto-rotate are each declared on their own.
    func testTheInputRowFollowsTheDeclaredCapabilities() {
        func rows(_ input: MonitorSettingsInputSource?) -> [MonitorSettingsRow] {
            typed(support: nil, information: nil, input: input).rows(.controls, library: false)
        }
        XCTAssertEqual(rows(nil), [.safety])
        XCTAssertEqual(rows(.init()), [.safety], "An input source with no capability is no row")
        XCTAssertEqual(rows(.init(remoteShutter: .init(enabled: binding, title: "SIMULATED", help: "SIMULATED"))),
            [.safety, .input])
        XCTAssertEqual(rows(.init(autoRotate: .init(enabled: binding, help: "SIMULATED"))), [.safety, .input])
    }

    /// S11-059: monitor presets are a Display card, first on the tab, and only where the host
    /// composes them.
    func testMonitorPresetsLeadTheDisplayTabOnlyWhereComposed() {
        let configuration = published(borrowed: true)
        XCTAssertFalse(configuration.rows(.display, library: false).contains(.monitorPresets))
        let presets = MonitorSetupPresetsModel(store: .init(storage: storage, key: "SIMULATED.presets"),
            parts: session.setupParts)
        XCTAssertEqual(configuration.withMonitorPresets(presets).rows(.display, library: false),
            [.monitorPresets, .hdrPanel, .displaySections])
    }

    /// S13-009 / S13-015 / S13-022: the readouts and layout card follows the monitor presets on the
    /// Display tab where the host composes a layout model or a positions reset, and not otherwise.
    func testTheReadoutsAndToolBarCardFollowsThePresetsWhereComposed() {
        let configuration = published(borrowed: true)
        XCTAssertFalse(configuration.rows(.display, library: false).contains(.interfaceLayout))
        XCTAssertFalse(configuration.withInterfaceLayout(nil, resetPositions: nil).rows(.display, library: false)
            .contains(.interfaceLayout))
        let layout = MonitorInterfaceLayoutModel(store: .init(storage: storage, key: "SIMULATED.interface"),
            videoTiles: [.iso, .whiteBalance], photoTiles: [.releaseMode])
        let presets = MonitorSetupPresetsModel(store: .init(storage: storage, key: "SIMULATED.presets"),
            parts: session.setupParts + [layout.setupPart])
        XCTAssertEqual(
            configuration.withMonitorPresets(presets).withInterfaceLayout(layout, resetPositions: {})
                .rows(.display, library: false),
            [.monitorPresets, .interfaceLayout, .hdrPanel, .displaySections])
        XCTAssertEqual(configuration.withInterfaceLayout(nil, resetPositions: {}).rows(.display, library: false),
            [.interfaceLayout, .hdrPanel, .displaySections], "A reset alone still shows the card")
    }

    func testAnAbsentHDRChoiceLeavesItsRowOutInsteadOfAnEmptyHelpFlag() {
        let without = published(borrowed: true, hdr: false)
        XCTAssertNil(without.display.hdr)
        XCTAssertEqual(without.rows(.display, library: false), [.displaySections])
        XCTAssertEqual(published(borrowed: true).rows(.display, library: false), [.hdrPanel, .displaySections])
        XCTAssertEqual(published(borrowed: true).display.hdr?.help, "SIMULATED hdr")
    }

    /// The REC border switch shares the Panel card: an app that stores it gets the card even
    /// without an HDR choice, and a host's own switch wins over the display owner's.
    func testTheRecordingBorderSwitchShowsThePanelCardWithoutHDR() {
        let toggle = MonitorSettingsToggle(value: binding, help: MonitorSettingsCopy.recordingBorder)
        let without = published(borrowed: true, hdr: false)
        XCTAssertEqual(without.withRecordingBorder(nil).rows(.display, library: false), [.displaySections])
        let offered = without.withRecordingBorder(toggle)
        XCTAssertEqual(offered.rows(.display, library: false), [.hdrPanel, .displaySections])
        XCTAssertEqual(offered.display.recordingBorder?.help, MonitorSettingsCopy.recordingBorder)
        let hosted = published(borrowed: true).withRecordingBorder(.init(value: binding, help: "SIMULATED host"))
        XCTAssertEqual(hosted.withRecordingBorder(toggle).display.recordingBorder?.help, "SIMULATED host")
    }

    /// #474: the device battery switch shares the Panel card too, alone or after the REC border,
    /// and a host's own switch wins over the display owner's.
    func testTheDeviceBatterySwitchShowsThePanelCardOnItsOwn() {
        let toggle = MonitorSettingsToggle(value: binding, help: MonitorSettingsCopy.deviceBattery)
        let without = published(borrowed: true, hdr: false)
        XCTAssertEqual(without.withDeviceBattery(nil).rows(.display, library: false), [.displaySections])
        let offered = without.withDeviceBattery(toggle)
        XCTAssertEqual(offered.rows(.display, library: false), [.hdrPanel, .displaySections])
        XCTAssertEqual(offered.display.deviceBattery?.help, MonitorSettingsCopy.deviceBattery)
        let hosted = published(borrowed: true).withDeviceBattery(.init(value: binding, help: "SIMULATED host"))
        XCTAssertEqual(hosted.withDeviceBattery(toggle).display.deviceBattery?.help, "SIMULATED host")
    }

    /// The shared scene's settings are the same typed domains a host composes: connection rows,
    /// the common Controls copy, and Help & Feedback over the shell's report and diagnostics.
    /// A2-78: one Processing card on the Link tab, after the connection and before the saved
    /// setups: the feed upscaler with the shared help, then the host's own processing rows.
    /// #464: the Link Speed card follows the connection facts only when the host offers it, and
    /// its value reads the same on every app.
    func testLinkSpeedCardIsOptionalAndFollowsTheConnection() {
        var tests = 0
        let speed = MonitorSettingsLinkSpeedSource(
            readout: "40 MB/s · USB 2 · peak 61 MB/s", isTesting: false, canTest: true) { tests += 1 }
        let configured = Configuration(safeArea: EdgeInsets(), phase: "SIMULATED phase", isLive: false,
            close: {}, disconnect: {}, feedback: {}, link: link.withLinkSpeed(speed),
            assist: .init(state: assist, switches: [], panels: nil),
            controls: .init(recordConfirmation: binding, haptics: .init(value: binding, help: ""),
                keepAwake: .init(value: binding, help: "")))
        XCTAssertEqual(configured.rows(.link, library: false), [.linkHealth, .connection, .linkSpeed, .savedCameras])
        XCTAssertEqual(typed(support: nil, information: nil).rows(.link, library: false),
            [.linkHealth, .connection, .savedCameras])
        XCTAssertEqual(speed.value, "40 MB/s · USB 2 · peak 61 MB/s")
        speed.test()
        XCTAssertEqual(tests, 1)
        XCTAssertEqual(MonitorSettingsLinkSpeedSource(readout: nil, isTesting: false, canTest: true) {}.value,
            "Not measured")
        XCTAssertEqual(MonitorSettingsLinkSpeedSource(readout: "SIMULATED", isTesting: true, canTest: true) {}.value,
            "Testing…")
        XCTAssertEqual(MonitorSettingsLinkSpeedSource(readout: "SIMULATED", status: "No clip on the card to read.",
            isTesting: false, canTest: true) {}.value, "No clip on the card to read.")
        XCTAssertTrue(MonitorSettingsLinkSpeedSource.help.contains("session peak"))
    }

    func testProcessingIsOneCardWithTheSharedUpscalerHelpBeforeTheSavedSetups() throws {
        var chosen = MonitorUpscaler.lanczos
        let hostRow = MonitorSettingsSourceProperty(id: "processing.host", title: "SIMULATED host processing",
            help: "SIMULATED", value: .reported("SIMULATED"))
        let processing = MonitorSettingsProcessingSource(
            upscaler: Binding(get: { chosen }, set: { chosen = $0 }), supported: [.off, .lanczos], rows: [hostRow])
        let configured = Configuration(safeArea: EdgeInsets(), phase: "SIMULATED phase", isLive: false,
            close: {}, disconnect: {}, feedback: {},
            link: .init(transport: "SIMULATED", transportHelp: "", phase: "", phaseHelp: "", network: nil,
                networkHelp: "", signalBars: nil, saved: [], savedHelp: "", processing: processing),
            assist: .init(state: assist, switches: [], panels: nil),
            controls: .init(recordConfirmation: binding, haptics: .init(value: binding, help: ""),
                keepAwake: .init(value: binding, help: "")))
        XCTAssertEqual(configured.rows(.link, library: false), [.linkHealth, .connection, .processing, .savedCameras])
        let group = try XCTUnwrap(processing.group)
        XCTAssertEqual(group.title, "Processing")
        XCTAssertEqual(group.properties.map(\.id), ["processing.upscaler", "processing.host"])
        XCTAssertEqual(group.properties.first?.title, "Feed Upscaler")
        XCTAssertEqual(group.properties.first?.help, MonitorSettingsCopy.feedUpscaler)
        guard case .choice(let choice)? = group.properties.first?.value else { return XCTFail("upscaler is a choice") }
        XCTAssertEqual(choice.options, ["Off", "Fast"])
        choice.selection.wrappedValue = "Off"
        XCTAssertEqual(chosen, .off)
        XCTAssertNil(MonitorSettingsProcessingSource(upscaler: .constant(.lanczos), supported: [.lanczos]).group,
            "One upscaler and no host rows leaves the card out")
    }

    func testTheSharedSceneFormBuildsTheTypedDomains() {
        var reported = 0, diagnostics = 0
        let actions = ShellActions(diagnostics: { diagnostics += 1 }, reportProblem: { reported += 1 })
        let screen = Screen(shell: shell, brand: "SIMULATED", actions: actions, preferences: preferences,
            display: display, assist: assist, library: nil, operatorSession: session)
        let scene = screen.sceneConfiguration(safeArea: EdgeInsets())
        XCTAssertEqual(scene.tabs(library: false), [.link, .assist, .controls, .display, .system],
            "No media library and no sharing: no Storage or Sharing tab")
        XCTAssertEqual(scene.rows(.link, library: false), [.linkHealth, .connection])
        XCTAssertEqual(scene.link.transport, "Not connected")
        XCTAssertEqual(scene.link.transportHelp, "How this phone reaches the camera.")
        XCTAssertEqual(scene.rows(.controls, library: false), [.safety])
        XCTAssertEqual(scene.controls.keepAwake.help, MonitorSettingsCopy.keepScreenAwake)
        XCTAssertEqual(scene.rows(.display, library: false), [.hdrPanel, .displaySections])
        XCTAssertEqual(scene.rows(.system, library: false), [.support])
        guard let support = scene.support else { return XCTFail("The scene has Help & Feedback") }
        XCTAssertNil(support.consent, "The scene offers no automatic reports switch")
        support.report()
        XCTAssertEqual(reported, 1)
        let rows = support.configuredSupportActions(reportPreparing: false)
        XCTAssertEqual(rows.map(\.id), ["support.diagnostics"])
        rows.first?.action()
        XCTAssertEqual(diagnostics, 1)
        scene.controls.keepAwake.value.wrappedValue = false
        XCTAssertFalse(preferences.keepScreenAwake, "The scene's Keep screen awake row writes the shared store")
    }
}
#endif
