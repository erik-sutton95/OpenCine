import Foundation

/// One step of the camera magnifier: the `LiveViewZoomArea` value to write and the magnification
/// it shows. `percent` 0 is the entire display.
public struct NikonFocusPunchStep: Equatable, Sendable {
    public let zoomArea: UInt16
    public let percent: Int

    public init(zoomArea: UInt16, percent: Int) {
        self.zoomArea = zoomArea
        self.percent = percent
    }

    /// `Off`, or the magnification (`200%`).
    public var label: String { percent == 0 ? NikonFocusPunch.offLabel : "\(percent)%" }
}

/// Focus Punch: the camera's own live view magnifier, `LiveViewZoomArea` (0xD1BD), so the picture
/// the app receives carries sensor detail instead of a pinch-zoomed JPEG.
///
/// Nikon MTP spec: the value is the zoom-area width and 0 is the entire display. Each body lists
/// its own values per display (ZR monitor 2400, 1200, 600 and 300 for 50 to 400%; Z9 monitor 2048
/// to 256 and EVF 2560 to 320; Z6III stops at 200%), and the descriptor enumerates both displays.
/// A value written for the other display lands on the same magnification, so the ladder keeps one
/// value per magnification, in descriptor order. A value no spec lists is left out.
///
/// The magnified picture reaches the app only in standby. During a take, or with HDMI connected in
/// video mode, `GetLiveViewImageEx` stays whole-frame and only the body's screen is magnified, and
/// during a take only 100% may be set. The body refuses to start recording while magnified
/// (MovieRecProhibitionCondition bit 12), so the sessions write 0 before StartMovieRecInCard.
public enum NikonFocusPunch {
    /// The entire display.
    public static let offLabel = "Off"
    public static let off = NikonFocusPunchStep(zoomArea: 0, percent: 0)
    /// A magnified readback whose value no spec lists.
    public static let unknownLabel = "On"

    /// Why PUNCH is not offered during a take.
    public static let recordingReason =
        "PUNCH works in standby: during a take the camera does not magnify the picture it sends."

    /// Zoom-area widths the Z specs list (ZR, Z9, Z8, Zf, Z6III, Z5II, Z50II and the older bodies,
    /// monitor and EVF), by magnification.
    static let percentByZoomArea: [UInt16: Int] = [
        3200: 50, 2560: 50, 2400: 50, 2048: 50, 1440: 50,
        1600: 100, 1280: 100, 1200: 100, 1024: 100, 720: 100,
        800: 200, 640: 200, 600: 200, 512: 200, 360: 200,
        320: 400, 300: 400, 256: 400, 180: 400,
    ]

    /// The magnification of a zoom-area value: 0 for the entire display, nil when no spec lists it.
    public static func percent(zoomArea: UInt16) -> Int? {
        zoomArea == 0 ? 0 : percentByZoomArea[zoomArea]
    }

    /// The ladder from the property descriptor's enumeration: Off, then one step per magnification,
    /// lowest first. Empty when the body lists no magnification this table knows.
    public static func ladder(descriptorValues: [UInt32]) -> [NikonFocusPunchStep] {
        var byPercent: [Int: NikonFocusPunchStep] = [:]
        for raw in descriptorValues {
            guard raw > 0, raw <= UInt32(UInt16.max) else { continue }
            let zoomArea = UInt16(raw)
            guard let percent = percentByZoomArea[zoomArea], byPercent[percent] == nil else {
                continue
            }
            byPercent[percent] = NikonFocusPunchStep(zoomArea: zoomArea, percent: percent)
        }
        guard !byPercent.isEmpty else { return [] }
        return [off] + byPercent.values.sorted { $0.percent < $1.percent }
    }

    /// The readback label: `Off`, the magnification, or `On` for a value no spec lists.
    public static func label(zoomArea: UInt16) -> String {
        guard let percent = percent(zoomArea: zoomArea) else { return unknownLabel }
        return NikonFocusPunchStep(zoomArea: zoomArea, percent: percent).label
    }

    /// Whether a readback label means the camera is magnified.
    public static func isPunched(label: String?) -> Bool {
        guard let label else { return false }
        return label != offLabel
    }

    /// The step a ladder label names, nil when it is not on the ladder.
    public static func step(label: String, in ladder: [NikonFocusPunchStep]) -> NikonFocusPunchStep?
    {
        ladder.first { $0.label == label }
    }

    /// The UINT16 write for a step.
    public static func write(_ step: NikonFocusPunchStep) -> PTPCameraPropertyWrite {
        PTPCameraPropertyWrite(
            property: .liveViewZoomArea, data: Data(ByteCoding.uint16LE(step.zoomArea)))
    }

    /// Back to the entire display: the one-tap exit and the write before recording starts.
    public static let exitWrite = write(off)

    /// Why PUNCH is not offered now, nil when it is.
    public static func unavailableReason(isRecording: Bool) -> String? {
        isRecording ? recordingReason : nil
    }

    /// Whether recording must first put the magnifier back: the app punched in, or the header
    /// shows the body magnified (the operator may have pressed the body's zoom button).
    public static func needsExitBeforeRecording(punchLabel: String?, frameEnlarged: Bool) -> Bool {
        frameEnlarged || isPunched(label: punchLabel)
    }
}

/// The camera magnifier's window, from the LiveViewObject header (Nikon MTP spec: display area size
/// at offsets 20 and 22, display centre at 24 and 26, in whole-size coordinates). The display area
/// equals the whole size when the picture is not enlarged.
public struct PTPLiveViewZoomWindow: Equatable, Sendable {
    public let wholeWidth: Int
    public let wholeHeight: Int
    public let width: Int
    public let height: Int
    public let centerX: Int
    public let centerY: Int

    public init(
        wholeWidth: Int, wholeHeight: Int, width: Int, height: Int, centerX: Int, centerY: Int
    ) {
        self.wholeWidth = wholeWidth
        self.wholeHeight = wholeHeight
        self.width = width
        self.height = height
        self.centerX = centerX
        self.centerY = centerY
    }

    /// The body shows less than the whole frame.
    public var isEnlarged: Bool {
        width > 0 && height > 0 && wholeWidth > 0 && wholeHeight > 0
            && (width < wholeWidth || height < wholeHeight)
    }

    /// The window's top left corner in whole-size coordinates.
    public var originX: Int { centerX - width / 2 }
    public var originY: Int { centerY - height / 2 }

    /// `focus` re-expressed on the magnified picture: the window is the coordinate space, boxes
    /// move with it, and a box wholly outside the window is dropped (the selection follows).
    public func pictureFocus(_ focus: PTPLiveViewFocusInfo) -> PTPLiveViewFocusInfo {
        var boxes: [PTPLiveViewAFBox] = []
        var selected: Int?
        for (index, box) in focus.boxes.enumerated() {
            let x = box.centerX - originX
            let y = box.centerY - originY
            let outside =
                x + box.width / 2 < 0 || y + box.height / 2 < 0
                || x - box.width / 2 > width || y - box.height / 2 > height
            if outside { continue }
            if focus.selectedBoxIndex == index { selected = boxes.count }
            boxes.append(
                PTPLiveViewAFBox(centerX: x, centerY: y, width: box.width, height: box.height))
        }
        return PTPLiveViewFocusInfo(
            coordinateWidth: width,
            coordinateHeight: height,
            focusResult: focus.focusResult,
            subjectDetectionActive: focus.subjectDetectionActive,
            trackingAFActive: focus.trackingAFActive,
            selectedBoxIndex: selected,
            boxes: boxes)
    }

    /// A point on the magnified picture (window coordinates) in whole-size coordinates, clamped to
    /// the frame: what `ChangeAfArea` takes.
    public func wholePoint(x: Int, y: Int) -> (x: Int, y: Int) {
        (
            min(max(originX + x, 0), wholeWidth),
            min(max(originY + y, 0), wholeHeight)
        )
    }
}
