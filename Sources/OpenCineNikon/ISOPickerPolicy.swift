/// ISO picker layout and recording-lock rules for Nikon movie sensitivity.
///
/// The drum is the body's own list for the codec (OpenCine #433): its MovieExposureIndex 0xD1AA
/// descriptor in every codec but R3D NE, and in R3D NE (ZR only) the dual-base MovieISOSensitivity
/// 0x0001D09E descriptor, which describes only the active base circuit. Both follow the codec, tone
/// and ISO step (Nikon MTP spec (ZR)). The ZR-shaped ladders below stand in while the body lists
/// none. R3D NE shows separate low/high base circuits; other codecs auto-switch the circuit, so a ZR
/// sees one drum with both native bases marked and other bodies see no marks.
public enum ISOPickerPolicy: Sendable {
    /// Low-base ISO steps (200–3200).
    public static let lowBaseOptions: [String] = [
        "200", "250", "320", "400", "500", "640", "800", "1000", "1250", "1600",
        "2000", "2500", "3200",
    ]

    /// High-base ISO steps (1600–25600).
    public static let highBaseOptions: [String] = [
        "1600", "2000", "2500", "3200", "4000", "5000", "6400", "8000", "10000",
        "12800", "16000", "20000", "25600",
    ]

    /// Native low-base ISO flagged in the drum.
    public static let lowBaseMarker = "800"

    /// Native high-base ISO flagged in the drum.
    public static let highBaseMarker = "6400"

    /// Single-drum ISO steps for codecs that auto-switch base circuits (union of both ranges).
    public static let unifiedOptions: [String] = {
        var seen = Set<String>()
        var merged: [String] = []
        for value in lowBaseOptions + highBaseOptions where seen.insert(value).inserted {
            merged.append(value)
        }
        return merged
    }()

    /// Whether the active codec is R3D NE (accepts raw or shortened camera labels).
    public static func isR3DNECodec(_ codec: String) -> Bool {
        MonitorTextFormat.codecShortLabel(codec) == "R3D NE"
    }

    /// R3D NE keeps separate LOW/HIGH base drums; every other codec uses a unified drum.
    public static func showsDualBaseCircuits(codec: String) -> Bool {
        isR3DNECodec(codec)
    }

    /// Non-R3D NE codecs use Auto On/Off tabs instead of dual-base circuits.
    /// Empty/unknown codec stays closed until the body reports a real file type.
    public static func showsAutoISOControl(codec: String) -> Bool {
        let trimmed = codec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !showsDualBaseCircuits(codec: trimmed)
    }

    /// Whether movie ISO auto is active (`MovieISOAutoControl` / `MovISOAutoControl` 0xD0AD).
    ///
    /// This is independent of exposure-program Auto (P/A/S/M). Unpolled (`nil`) means manual until
    /// the body reports otherwise so the drum is not falsely locked. CODEC-GATED: auto ISO does
    /// not exist under R3D NE — the body's flag simply keeps its last non-R3D value while inert,
    /// so a raw `true` there is stale state, not Auto (it rendered "A800" readouts in a codec
    /// that cannot auto). Every auto-ISO consumer routes through this answer.
    public static func isAutoISOActive(isoAuto: Bool?, codec: String) -> Bool {
        guard !isR3DNECodec(codec) else { return false }
        return isoAuto == true
    }

    /// The movie ISO readout while Auto ISO is active: the body's working sensitivity with an
    /// `A` prefix ("A3200"), so the strip tracks what Auto chose. `nil` when Auto is not active
    /// or the working ISO is unknown (the common "Auto" label then stands).
    public static func autoISOLabel(iso: Int?, isoAuto: Bool?, codec: String) -> String? {
        guard isAutoISOActive(isoAuto: isoAuto, codec: codec), let iso, iso > 0 else { return nil }
        return "A\(iso)"
    }

    /// Whether the operator may write a manual movie ISO value for this codec / mode.
    ///
    /// - **R3D NE** (dual-base): always manual ISO — the body forces dual-base circuits even in
    ///   A/S/P; exposure program does not own sensitivity.
    /// - **Other codecs**: only **M** accepts Auto Off + ISO drum writes; P/A/S/Auto keep
    ///   sensitivity camera-owned. Fail closed when the mode is unknown.
    public static func allowsManualISO(codec: String, exposureMode: String?) -> Bool {
        if showsDualBaseCircuits(codec: codec) { return true }
        return exposureMode == "M"
    }

    /// True when the ISO value drum is camera-owned (Auto On, or non-R3D mode is not M).
    ///
    /// Always `false` for R3D NE dual-base (manual circuits); recording lock is separate.
    public static func isISOValueCameraOwned(
        codec: String,
        isoAuto: Bool?,
        exposureMode: String?
    ) -> Bool {
        if showsDualBaseCircuits(codec: codec) { return false }
        return isAutoISOActive(isoAuto: isoAuto, codec: codec)
            || !allowsManualISO(codec: codec, exposureMode: exposureMode)
    }

    /// Label written for Auto On (`MovISOAutoControl` UINT8 = 1).
    public static let autoISOOnLabel = "ON"

    /// Label written for Auto Off (`MovISOAutoControl` UINT8 = 0).
    public static let autoISOOffLabel = "OFF"

    /// ISO cannot be changed while recording in R3D NE; other codecs allow mid-roll ISO changes.
    public static func blocksISOChangeWhileRecording(codec: String, isRecording: Bool) -> Bool {
        isR3DNECodec(codec) && isRecording
    }

    /// Star markers for the active layout. Dual-base (a ZR in R3D NE) marks one native base per
    /// circuit tab; the single drum marks both native bases only on a ZR, since 800 and 6400 are
    /// the ZR's and no other body's.
    public static func markedValues(codec: String, modeIndex: Int, cameraName: String?)
        -> Set<String>
    {
        if showsDualBaseCircuits(codec: codec) {
            guard modeIndex == 0 || modeIndex == 1 else { return [] }
            return [modeIndex == 0 ? lowBaseMarker : highBaseMarker]
        }
        return marksNativeBases(cameraName: cameraName) ? [lowBaseMarker, highBaseMarker] : []
    }

    /// True for a ZR, the only body whose native bases (800 and 6400) the drum marks.
    public static func marksNativeBases(cameraName: String?) -> Bool {
        guard let cameraName else { return false }
        return ZCameraBodyGeneration.matchedToken(fromCameraName: cameraName)?.token == "ZR"
    }

    /// The descriptor that lists the codec's movie ISO values: dual-base MovieISOSensitivity in
    /// R3D NE, MovieExposureIndex otherwise (the body refuses each in the other's codecs).
    public static func descriptorProperty(codec: String) -> PTPPropertyCode {
        showsDualBaseCircuits(codec: codec) ? .movieISOSensitivity : .movieExposureIndex
    }

    /// The body's ISO list (a 0xD1AA, 0x0001D09E or ExposureIndexEx 0xD0B4 descriptor) as drum
    /// labels: whole ISO values, low to high, each once. The descriptor already follows the codec,
    /// tone and step, so nothing is trimmed to a range.
    public static func labels(advertised raw: [UInt32]) -> [String] {
        Set(raw.filter { $0 > 0 }).sorted().map(String.init)
    }

    /// The body's list for a tab, or nil when it lists none. A dual-base tab takes it only when
    /// every value sits inside that circuit's ladder range: the body describes only its active
    /// circuit, so a list read before a base switch belongs to the other tab.
    static func bodyList(_ advertised: [String]?, circuit: [String]?) -> [String]? {
        guard let advertised, !advertised.isEmpty else { return nil }
        guard let circuit,
            let low = circuit.first.flatMap({ UInt32($0) }),
            let high = circuit.last.flatMap({ UInt32($0) })
        else { return advertised }
        let fits = advertised.allSatisfy { UInt32($0).map { (low...high).contains($0) } ?? false }
        return fits ? advertised : nil
    }

    /// Subtitle shown under the ISO picker header.
    public static func pickerSubtitle(codec: String, exposureMode: String? = nil) -> String {
        if showsDualBaseCircuits(codec: codec) { return "Sensitivity · dual base" }
        if showsAutoISOControl(codec: codec) {
            if allowsManualISO(codec: codec, exposureMode: exposureMode) {
                return "Sensitivity · auto / manual"
            }
            return "Sensitivity · auto (M mode for manual)"
        }
        return "Sensitivity"
    }

    /// Mode tabs for the ISO picker.
    /// R3D NE → Low/High base; other codecs → Auto On / Auto Off (Auto Off only in M mode).
    public static func pickerModes(codec: String, exposureMode: String? = nil) -> [ISOPickerMode] {
        if showsDualBaseCircuits(codec: codec) {
            return [
                ISOPickerMode(
                    title: "Low Base",
                    detail: "\(lowBaseMarker) · 200-3200",
                    options: lowBaseOptions,
                    base: lowBaseMarker
                ),
                ISOPickerMode(
                    title: "High Base",
                    detail: "\(highBaseMarker) · 1600-25600",
                    options: highBaseOptions,
                    base: highBaseMarker
                ),
            ]
        }
        if showsAutoISOControl(codec: codec) {
            var modes = [
                ISOPickerMode(
                    title: "Auto On",
                    detail: "Camera controls ISO",
                    options: unifiedOptions,
                    base: lowBaseMarker,
                    activatesAutoISO: true
                )
            ]
            // Manual ISO / Auto Off only when the exposure dial is M (non-R3D).
            if allowsManualISO(codec: codec, exposureMode: exposureMode) {
                modes.append(
                    ISOPickerMode(
                        title: "Auto Off",
                        detail: "Manual ISO",
                        options: unifiedOptions,
                        base: lowBaseMarker,
                        activatesAutoISO: false
                    )
                )
            }
            return modes
        }
        return []
    }

    /// Options for the active ISO layout and mode tab: the body's list for the codec
    /// (`advertised`), else the tab's ladder.
    ///
    /// When Auto is driving a value outside the list (e.g. 51200), `includingLiveISO` injects it
    /// so the locked drum can centre on the body's working sensitivity.
    public static func options(
        codec: String,
        modeIndex: Int,
        includingLiveISO: String? = nil,
        advertised: [String]? = nil
    ) -> [String] {
        let modes = pickerModes(codec: codec)
        let ladder =
            (!modes.isEmpty && modes.indices.contains(modeIndex))
            ? modes[modeIndex].options : unifiedOptions
        var base =
            bodyList(advertised, circuit: showsDualBaseCircuits(codec: codec) ? ladder : nil)
            ?? ladder
        if let live = includingLiveISO?.trimmingCharacters(in: .whitespacesAndNewlines),
            !live.isEmpty,
            live.allSatisfy(\.isNumber),
            !base.contains(live)
        {
            let liveValue = UInt32(live) ?? 0
            if let insertAt = base.firstIndex(where: { (UInt32($0) ?? 0) > liveValue }) {
                base.insert(live, at: insertAt)
            } else {
                base.append(live)
            }
        }
        return base
    }

    /// Active mode tab for Auto ISO codecs: 0 = Auto On, 1 = Auto Off (when available).
    public static func autoISOModeIndex(
        codec: String,
        isoAuto: Bool?,
        exposureMode: String? = nil
    ) -> Int {
        // Without Auto Off (non-M on non-R3D), stay on the only tab.
        guard allowsManualISO(codec: codec, exposureMode: exposureMode) else { return 0 }
        return isAutoISOActive(isoAuto: isoAuto, codec: codec) ? 0 : 1
    }
}

/// One segmented mode under the ISO picker (LOW/HIGH base or Auto On/Off).
public struct ISOPickerMode: Equatable, Sendable {
    public let title: String
    public let detail: String?
    public let options: [String]
    public let base: String
    /// When non-nil, selecting this tab should switch camera auto-ISO on (`true`) or off (`false`).
    public let activatesAutoISO: Bool?

    public init(
        title: String,
        detail: String? = nil,
        options: [String],
        base: String,
        activatesAutoISO: Bool? = nil
    ) {
        self.title = title
        self.detail = detail
        self.options = options
        self.base = base
        self.activatesAutoISO = activatesAutoISO
    }
}
