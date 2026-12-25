import Foundation
import OpenCineMedia

/// DISP 1 Live, DISP 2 Clean and DISP 3 Command. A source declares which it offers
/// (`MonitorOperatorSessionModel.declare(modes:)`): Command only where the source supplies a
/// camera dashboard in place of the picture.
public enum MonitorDisplayMode: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case live
    case clean
    case command

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .live: localized("Live")
        case .clean: localized("Clean")
        case .command: localized("Command")
        }
    }

    public var settingsTitle: String {
        switch self {
        case .live: localized("DISP 1 · Live")
        case .clean: localized("DISP 2 · Clean")
        case .command: localized("DISP 3 · Command")
        }
    }

    public var settingsCaption: String {
        switch self {
        case .live:
            "The full monitor. Set what it shows in Edit view."
        case .clean:
            "A stripped-back image. Same elements as DISP 1. Status, tool and capture bars start off. Pin which view assists stay on."
        case .command:
            "The camera dashboard in place of the picture. Only the rail is yours to arrange."
        }
    }
}

/// Per-display visibility for live and clean monitor layouts.
public struct MonitorDisplayChrome: Equatable, Codable, Sendable {
    /// Containers first, then rail / on-feed chrome, then status-bar cells last so
    /// Edit-view badges keep the big boxes' preferred corners.
    public enum Section: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
        case statusBar
        case toolBar
        case cameraValues
        case lockButton
        case batteries
        case railRecord
        case railMedia
        case railSettings
        case zoomChip
        case gimbalStick
        case focusBox
        case recReadout
        case timecode
        case format
        case codec
        case color
        case storage
        case fps
        /// An app's on-picture focus accessory (`MonitorOperatorFocusAccessoryViews`). Offered
        /// only by a host that composes one; a running move shows its transport regardless.
        case focusAccessory

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .statusBar: localized("Status Bar")
            case .toolBar: localized("Tool Bar")
            case .cameraValues: localized("Camera Values")
            case .lockButton: localized("Lock Button")
            case .batteries: localized("Batteries")
            case .railRecord: localized("Record")
            case .railMedia: localized("Media")
            case .railSettings: localized("Settings")
            case .zoomChip: localized("Zoom Chip")
            case .gimbalStick: localized("Gimbal Stick")
            case .focusBox: localized("Face Box")
            case .focusAccessory: localized("Focus Panel")
            case .recReadout: String(localized: "settings.recording.indicator", defaultValue: "REC", bundle: .module)
            case .timecode: localized("Timecode")
            case .format: localized("Format")
            case .codec: localized("Codec")
            case .color: localized("Color")
            case .storage: localized("Storage")
            case .fps: localized("FPS")
            }
        }
    }

    public var statusBar = true
    public var toolBar = true
    public var cameraValues = true
    public var lockButton = true
    public var batteries = true
    public var recReadout = true
    public var timecode = true
    public var format = true
    /// The recording codec chip, for sources that report one apart from the format.
    public var codec = true
    public var color = true
    public var storage = true
    public var fps = true
    public var railRecord = true
    public var railMedia = true
    public var railSettings = true
    public var zoomChip = true
    public var gimbalStick = true
    public var focusBox = true
    /// Arrived after the other sections: a layout saved before it takes its mode's default.
    public var focusAccessory = true

    public init(
        statusBar: Bool = true,
        toolBar: Bool = true,
        cameraValues: Bool = true,
        lockButton: Bool = true,
        batteries: Bool = true,
        recReadout: Bool = true,
        timecode: Bool = true,
        format: Bool = true,
        codec: Bool = true,
        color: Bool = true,
        storage: Bool = true,
        fps: Bool = true,
        railRecord: Bool = true,
        railMedia: Bool = true,
        railSettings: Bool = true,
        zoomChip: Bool = true,
        gimbalStick: Bool = true,
        focusBox: Bool = true,
        focusAccessory: Bool = true,
    ) {
        self.statusBar = statusBar
        self.toolBar = toolBar
        self.cameraValues = cameraValues
        self.lockButton = lockButton
        self.batteries = batteries
        self.recReadout = recReadout
        self.timecode = timecode
        self.format = format
        self.codec = codec
        self.color = color
        self.storage = storage
        self.fps = fps
        self.railRecord = railRecord
        self.railMedia = railMedia
        self.railSettings = railSettings
        self.zoomChip = zoomChip
        self.gimbalStick = gimbalStick
        self.focusBox = focusBox
        self.focusAccessory = focusAccessory
    }

    private enum CodingKeys: String, CodingKey {
        case statusBar, toolBar, cameraValues, lockButton, batteries, recReadout, timecode, format,
            codec, color, storage, fps, railRecord, railMedia, railSettings, zoomChip, gimbalStick,
            focusBox, focusAccessory
    }

    /// The stock layout a decoder fills keys from that arrived after a layout was saved
    /// (`MonitorDisplayPreferences` sets it per mode). Without it, the live default.
    static let defaultsKey = CodingUserInfoKey(rawValue: "MonitorDisplayChrome.defaults")!

    /// Every pre-codec key is required (an incomplete blob keeps the whole-value fallback);
    /// `codec` arrived later, so a layout saved before it shows the codec chip.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        statusBar = try c.decode(Bool.self, forKey: .statusBar)
        toolBar = try c.decode(Bool.self, forKey: .toolBar)
        cameraValues = try c.decode(Bool.self, forKey: .cameraValues)
        lockButton = try c.decode(Bool.self, forKey: .lockButton)
        batteries = try c.decode(Bool.self, forKey: .batteries)
        recReadout = try c.decode(Bool.self, forKey: .recReadout)
        timecode = try c.decode(Bool.self, forKey: .timecode)
        format = try c.decode(Bool.self, forKey: .format)
        codec = try c.decodeIfPresent(Bool.self, forKey: .codec) ?? true
        color = try c.decode(Bool.self, forKey: .color)
        storage = try c.decode(Bool.self, forKey: .storage)
        fps = try c.decode(Bool.self, forKey: .fps)
        railRecord = try c.decode(Bool.self, forKey: .railRecord)
        railMedia = try c.decode(Bool.self, forKey: .railMedia)
        railSettings = try c.decode(Bool.self, forKey: .railSettings)
        zoomChip = try c.decode(Bool.self, forKey: .zoomChip)
        gimbalStick = try c.decode(Bool.self, forKey: .gimbalStick)
        focusBox = try c.decode(Bool.self, forKey: .focusBox)
        let defaults = decoder.userInfo[Self.defaultsKey] as? MonitorDisplayChrome ?? .liveDefaults
        focusAccessory = try c.decodeIfPresent(Bool.self, forKey: .focusAccessory) ?? defaults.focusAccessory
    }

    public static let liveDefaults = MonitorDisplayChrome()

    public static let cleanDefaults = MonitorDisplayChrome(
        statusBar: false,
        toolBar: false,
        cameraValues: false,
        lockButton: false,
        batteries: true,
        recReadout: true,
        timecode: true,
        format: true,
        color: true,
        storage: true,
        fps: true,
        railRecord: true,
        railMedia: true,
        railSettings: true,
        zoomChip: true,
        gimbalStick: true,
        focusBox: true,
        focusAccessory: false
    )

    public func isVisible(_ section: Section) -> Bool {
        switch section {
        case .statusBar: statusBar
        case .toolBar: toolBar
        case .cameraValues: cameraValues
        case .lockButton: lockButton
        case .batteries: batteries
        case .railRecord: railRecord
        case .railMedia: railMedia
        case .railSettings: railSettings
        case .zoomChip: zoomChip
        case .gimbalStick: gimbalStick
        case .focusBox: focusBox
        case .focusAccessory: focusAccessory
        case .recReadout: recReadout
        case .timecode: timecode
        case .format: format
        case .codec: codec
        case .color: color
        case .storage: storage
        case .fps: fps
        }
    }

    public mutating func toggle(_ section: Section) {
        switch section {
        case .statusBar: statusBar.toggle()
        case .toolBar: toolBar.toggle()
        case .cameraValues: cameraValues.toggle()
        case .lockButton: lockButton.toggle()
        case .batteries: batteries.toggle()
        case .railRecord: railRecord.toggle()
        case .railMedia: railMedia.toggle()
        case .railSettings: railSettings.toggle()
        case .zoomChip: zoomChip.toggle()
        case .gimbalStick: gimbalStick.toggle()
        case .focusBox: focusBox.toggle()
        case .focusAccessory: focusAccessory.toggle()
        case .recReadout: recReadout.toggle()
        case .timecode: timecode.toggle()
        case .format: format.toggle()
        case .codec: codec.toggle()
        case .color: color.toggle()
        case .storage: storage.toggle()
        case .fps: fps.toggle()
        }
    }

    /// Live and clean offer the same list with different defaults. Command has no picture, so
    /// only the rail cluster is the operator's to arrange there; the rest keeps its stock value.
    public static func isConfigurable(_ section: Section, in mode: MonitorDisplayMode) -> Bool {
        switch mode {
        case .live, .clean: true
        case .command:
            [.lockButton, .batteries, .railRecord, .railMedia, .railSettings].contains(section)
        }
    }

    /// The stock layout of `mode`.
    public static func defaults(for mode: MonitorDisplayMode) -> MonitorDisplayChrome {
        mode == .clean ? cleanDefaults : liveDefaults
    }

    public static func configurableSections(in mode: MonitorDisplayMode) -> [Section] {
        Section.allCases.filter { isConfigurable($0, in: mode) }
    }
}

/// Saved live/clean layouts under app-supplied legacy keys. Reading performs no writes.
/// Apple retains whole-value fallback for incomplete or malformed Codable data.
public final class MonitorDisplayPreferences: @unchecked Sendable {
    public struct Keys: Sendable {
        public let live: String
        public let clean: String
        /// Present only for an app whose sources offer DISP 3.
        public let command: String?
        /// The REC border switch. Without a key the border stays on and Settings offers no switch.
        public let recordingBorder: String?
        /// The Touch AF switch (the live tray's AF chip). Without a key tap-to-focus stays on and
        /// the tray offers no chip.
        public let touchFocus: String?
        /// The device battery chip's switch. Without a key the phone or tablet battery stays beside
        /// the camera's and Settings offers no switch.
        public let deviceBattery: String?
        /// The live picture's rotation override (the tray's TURN chip). Without a key the picture
        /// always follows the camera and the tray offers no chip.
        public let feedRotation: String?

        public init(live: String, clean: String, command: String? = nil, recordingBorder: String? = nil,
            touchFocus: String? = nil, deviceBattery: String? = nil, feedRotation: String? = nil) {
            precondition(!live.isEmpty && !clean.isEmpty && live != clean)
            precondition(command.map { !$0.isEmpty && $0 != live && $0 != clean } ?? true)
            let switches = [recordingBorder, touchFocus, deviceBattery, feedRotation].compactMap { $0 }
            precondition(switches.allSatisfy { !$0.isEmpty && ![live, clean, command].contains($0) }
                && Set(switches).count == switches.count)
            self.live = live
            self.clean = clean
            self.command = command
            self.recordingBorder = recordingBorder
            self.touchFocus = touchFocus
            self.deviceBattery = deviceBattery
            self.feedRotation = feedRotation
        }
    }

    private let storage: UserDefaults
    private let keys: Keys

    public init(storage: UserDefaults, keys: Keys) {
        self.storage = storage
        self.keys = keys
    }

    public var live: MonitorDisplayChrome {
        get { read(keys.live, defaults: .liveDefaults) ?? .liveDefaults }
        set { write(newValue, key: keys.live) }
    }

    public var clean: MonitorDisplayChrome {
        get { read(keys.clean, defaults: .cleanDefaults) ?? .cleanDefaults }
        set { write(newValue, key: keys.clean) }
    }

    /// DISP 3's rail layout; stock (and not stored) when the app has no command key.
    public var command: MonitorDisplayChrome {
        get { keys.command.flatMap { read($0, defaults: .liveDefaults) } ?? .liveDefaults }
        set { if let key = keys.command { write(newValue, key: key) } }
    }

    /// Whether the app stores the REC border switch, so Settings can offer it.
    public var offersRecordingBorder: Bool { keys.recordingBorder != nil }

    /// The red frame around the screen while the camera records. On unless the operator turned it
    /// off; an app without a key always shows it and stores nothing.
    public var recordingBorder: Bool {
        get { flag(keys.recordingBorder) }
        set { setFlag(newValue, keys.recordingBorder) }
    }

    /// Whether the app stores the Touch AF switch, so the live tray can offer its AF chip.
    public var offersTouchFocus: Bool { keys.touchFocus != nil }

    /// Tap-to-focus on the picture. On unless the operator turned it off; an app without a key
    /// always keeps it on and stores nothing.
    public var touchFocus: Bool {
        get { flag(keys.touchFocus) }
        set { setFlag(newValue, keys.touchFocus) }
    }

    /// Whether the app stores the device battery switch, so Settings can offer it.
    public var offersDeviceBattery: Bool { keys.deviceBattery != nil }

    /// This phone's or tablet's own battery chip beside the camera's. On unless the operator turned
    /// it off (the system status bar is hidden on the monitor); without a key it always shows.
    public var deviceBattery: Bool {
        get { flag(keys.deviceBattery) }
        set { setFlag(newValue, keys.deviceBattery) }
    }

    /// Whether the app stores the picture's rotation override, so the live tray can offer TURN.
    public var offersFeedRotation: Bool { keys.feedRotation != nil }

    /// The live picture's rotation override. Auto unless the operator held a turn (an unknown stored
    /// value reads as Auto); without a key it always follows the camera and stores nothing.
    public var feedRotation: MonitorRotationOverride {
        get {
            keys.feedRotation.flatMap { storage.string(forKey: $0) }
                .flatMap(MonitorRotationOverride.init(rawValue:)) ?? .auto
        }
        set { if let key = keys.feedRotation { storage.set(newValue.rawValue, forKey: key) } }
    }

    /// An on-by-default switch under an optional key.
    private func flag(_ key: String?) -> Bool {
        guard let key, storage.object(forKey: key) != nil else { return true }
        return storage.bool(forKey: key)
    }

    private func setFlag(_ value: Bool, _ key: String?) {
        if let key { storage.set(value, forKey: key) }
    }

    /// Whether `mode` has a stored layout, for an app that seeds one from an older store once.
    public func hasStoredLayout(for mode: MonitorDisplayMode) -> Bool {
        let key: String? =
            switch mode {
            case .live: keys.live
            case .clean: keys.clean
            case .command: keys.command
            }
        return key.map { storage.data(forKey: $0) != nil } ?? false
    }

    private func read(_ key: String, defaults: MonitorDisplayChrome) -> MonitorDisplayChrome? {
        guard let data = storage.data(forKey: key) else { return nil }
        let decoder = JSONDecoder()
        decoder.userInfo[MonitorDisplayChrome.defaultsKey] = defaults
        return try? decoder.decode(MonitorDisplayChrome.self, from: data)
    }

    private func write(_ value: MonitorDisplayChrome, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            storage.set(data, forKey: key)
        }
    }
}
