import Foundation
import Testing

@testable import OpenCineNikon

/// Movie AF speed, when it applies and AF tracking sensitivity (Nikon MTP spec, every Z body), and
/// the operator's touch focus style on top of the tap-to-focus rule.
@Suite struct NikonMovieAutofocusTests {
    @Test func theThreeSettingsUseTheSpecCodesOnEveryBody() {
        #expect(PTPPropertyCode.movieAFSpeed.rawValue == 0xD17C)
        #expect(PTPPropertyCode.movieAFSpeedWhenToApply.rawValue == 0xD17D)
        #expect(PTPPropertyCode.movieAFTrackingSensitivity.rawValue == 0xD17E)
    }

    @Test func pickerWritesPutTheSpecBytesOnTheWire() {
        // INT8 speed: -5 slow to +5 fast, two's complement in one byte.
        #expect(
            PTPCameraPropertyWrite.request(control: .movieAFSpeed, label: "-5")
                == PTPCameraPropertyWrite(property: .movieAFSpeed, data: Data([0xFB])))
        #expect(
            PTPCameraPropertyWrite.request(control: .movieAFSpeed, label: "0")
                == PTPCameraPropertyWrite(property: .movieAFSpeed, data: Data([0x00])))
        #expect(
            PTPCameraPropertyWrite.request(control: .movieAFSpeed, label: "+5")
                == PTPCameraPropertyWrite(property: .movieAFSpeed, data: Data([0x05])))
        // UINT8 when-to-apply: 0 always, 1 only while recording.
        #expect(
            PTPCameraPropertyWrite.request(control: .movieAFSpeedApply, label: "Always")
                == PTPCameraPropertyWrite(property: .movieAFSpeedWhenToApply, data: Data([0])))
        #expect(
            PTPCameraPropertyWrite.request(control: .movieAFSpeedApply, label: "REC only")
                == PTPCameraPropertyWrite(property: .movieAFSpeedWhenToApply, data: Data([1])))
        // UINT8 sensitivity: 1 high to 7 low.
        #expect(
            PTPCameraPropertyWrite.request(control: .movieAFTrackingSensitivity, label: "1")
                == PTPCameraPropertyWrite(property: .movieAFTrackingSensitivity, data: Data([1])))
        #expect(
            PTPCameraPropertyWrite.request(control: .movieAFTrackingSensitivity, label: "7")
                == PTPCameraPropertyWrite(property: .movieAFTrackingSensitivity, data: Data([7])))
    }

    @Test func labelsOutsideTheSpecRangeEncodeNothing() {
        for label in ["-6", "+6", "6", "fast", ""] {
            #expect(PTPCameraPropertyWrite.request(control: .movieAFSpeed, label: label) == nil)
        }
        for label in ["0", "8", "High"] {
            #expect(
                PTPCameraPropertyWrite.request(control: .movieAFTrackingSensitivity, label: label)
                    == nil)
        }
        #expect(PTPCameraPropertyWrite.request(control: .movieAFSpeedApply, label: "Never") == nil)
    }

    @Test func theLaddersCoverTheSpecRangesInOrder() {
        #expect(
            NikonMovieAutofocus.speedOptions
                == ["-5", "-4", "-3", "-2", "-1", "0", "+1", "+2", "+3", "+4", "+5"])
        #expect(NikonMovieAutofocus.applyOptions == ["Always", "REC only"])
        #expect(
            NikonMovieAutofocus.trackingSensitivityOptions == ["1", "2", "3", "4", "5", "6", "7"])
        #expect(NikonMovieAutofocus.speedBase == "0")
        #expect(NikonMovieAutofocus.trackingSensitivityBase == "4")
    }

    @Test func readbackFillsTheSnapshotAndUnknownStaysNil() {
        let empty = PTPCameraPropertySnapshot()
        #expect(empty.movieAutofocus == NikonMovieAutofocus())
        let read =
            empty
            .applying(property: .movieAFSpeed, data: Data([0xFD]))  // -3
            .applying(property: .movieAFSpeedWhenToApply, data: Data([1]))
            .applying(property: .movieAFTrackingSensitivity, data: Data([2]))
        #expect(read.movieAutofocus.speed == "-3")
        #expect(read.movieAutofocus.applyWhen == "REC only")
        #expect(read.movieAutofocus.trackingSensitivity == "2")
        // A value outside the spec range is not a fact the picker can show.
        let odd = read.applying(property: .movieAFSpeed, data: Data([0x09]))
            .applying(property: .movieAFSpeedWhenToApply, data: Data([7]))
            .applying(property: .movieAFTrackingSensitivity, data: Data([0]))
        #expect(odd.movieAutofocus == NikonMovieAutofocus())
        // A later unrelated read keeps them.
        let kept = read.applying(property: .movieFocusMode, data: Data([2]))
        #expect(kept.movieAutofocus == read.movieAutofocus)
    }

    @Test func theMonitorPollReadsAllThreeOutsideATake() {
        let live = PTPPropertyCode.monitorPollOrder(isRecording: false)
        for property in NikonMovieAutofocus.properties {
            #expect(live.contains(property))
            #expect(PTPPropertyCode.isMonitoredChange(property))
        }
        // A take polls only the health set; the pickers are locked then anyway.
        let recording = PTPPropertyCode.monitorPollOrder(isRecording: true)
        #expect(NikonMovieAutofocus.properties.allSatisfy { !recording.contains($0) })
    }

    @Test func thePickersLockDuringATake() {
        #expect(NikonMovieAutofocus.isWritable(isRecording: false))
        #expect(!NikonMovieAutofocus.isWritable(isRecording: true))
        #expect(NikonMovieAutofocus.lockedReason(isRecording: true) != nil)
        #expect(NikonMovieAutofocus.lockedReason(isRecording: false) == nil)
    }

    // MARK: Touch focus style

    @Test func autoKeepsTheModeFollowingRule() {
        let auto = NikonTouchFocusStyle.auto
        // Video: AF-S needs the one-shot drive, the continuous modes chase the point.
        #expect(drives("AF-S", photography: false, style: auto))
        #expect(!drives("AF-C", photography: false, style: auto))
        #expect(!drives("AF-F", photography: false, style: auto))
        // Photo drives in every AF mode.
        #expect(drives("AF-C", photography: true, style: auto))
        #expect(!drives("MF", photography: true, style: auto))
        #expect(
            StillCapturePolicy.focusPointNeedsAutofocusDrive(focusMode: "AF-F", photography: false)
                == drives("AF-F", photography: false, style: auto),
            "the default style is Auto")
    }

    @Test func instantDrivesLikeAHalfPressInEveryAutofocusMode() {
        for mode in ["AF-S", "AF-C", "AF-F", "AF-A"] {
            #expect(drives(mode, photography: false, style: .instant))
            #expect(drives(mode, photography: true, style: .instant))
        }
        #expect(drives(nil, photography: false, style: .instant))
    }

    @Test func cinematicMovesOnlyThePointWhereTheBodyRunsContinuousAF() {
        #expect(!drives("AF-C", photography: false, style: .cinematic))
        #expect(!drives("AF-F", photography: false, style: .cinematic))
        // Photo AF-C too: the rack is the body's continuous loop at its AF speed.
        #expect(!drives("AF-C", photography: true, style: .cinematic))
        // A single-servo mode has no loop to chase the point, so a tap still focuses once.
        #expect(drives("AF-S", photography: false, style: .cinematic))
        #expect(drives("AF-S", photography: true, style: .cinematic))
    }

    @Test func manualFocusNeverDrivesWhateverTheStyle() {
        for style in NikonTouchFocusStyle.allCases {
            #expect(!drives("MF", photography: false, style: style))
            #expect(!drives("MF", photography: true, style: style))
        }
    }

    @Test func theStyleRoundTripsThroughItsStoredLabel() {
        #expect(NikonTouchFocusStyle.allCases.map(\.label) == ["Auto", "Instant", "Cinematic"])
        for style in NikonTouchFocusStyle.allCases {
            #expect(NikonTouchFocusStyle(label: style.label) == style)
        }
        #expect(NikonTouchFocusStyle(label: "Snappy") == nil)
    }

    private func drives(_ mode: String?, photography: Bool, style: NikonTouchFocusStyle) -> Bool {
        StillCapturePolicy.focusPointNeedsAutofocusDrive(
            focusMode: mode, photography: photography, style: style)
    }
}
