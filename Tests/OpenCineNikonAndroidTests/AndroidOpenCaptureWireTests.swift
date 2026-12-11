import Foundation
import OpenCineNikon
import Testing

@testable import OpenCineNikonAndroid

/// The primitive JNI encodings Kotlin's `SwiftCoreCameraSession` decodes for the body's open
/// capture runs (#458 focus shift, #459 interval timer).
@Suite struct AndroidOpenCaptureWireTests {
    private struct Lost: Error {}

    @Test func startPacksShotsAndSecondsOrTheRefusal() {
        let interval = NikonOpenCaptureStart(sort: .intervalTimer, responseParameters: [9, 90])
        #expect(AndroidOpenCaptureWire.start { interval } == 90 << 32 | 9)
        let shift = NikonOpenCaptureStart(sort: .focusShift, responseParameters: [20, 0])
        #expect(AndroidOpenCaptureWire.start { shift } == 20)
        #expect(
            AndroidOpenCaptureWire.start {
                throw NikonOpenCaptureRefusal(rawResponseCode: 0x200F)
            } == -(0x10000 + 0x200F))
        #expect(
            AndroidOpenCaptureWire.start { throw NikonOpenCaptureRefusal(rawResponseCode: nil) }
                == AndroidOpenCaptureWire.noAnswer)
        #expect(AndroidOpenCaptureWire.start { throw Lost() } == AndroidOpenCaptureWire.busy)
    }

    @Test func stopIsZeroOrTheRawRefusal() {
        #expect(AndroidOpenCaptureWire.stop {} == 0)
        #expect(
            AndroidOpenCaptureWire.stop { throw NikonOpenCaptureRefusal(rawResponseCode: 0x200F) }
                == 0x200F)
        #expect(
            AndroidOpenCaptureWire.stop { throw NikonOpenCaptureRefusal(rawResponseCode: nil) }
                == -3)
        #expect(AndroidOpenCaptureWire.stop { throw Lost() } == -2)
    }

    @Test func infoIsConditionShotsAndSeconds() {
        #expect(
            AndroidOpenCaptureWire.info(.init(condition: .focusShift, shots: 20, seconds: 0))
                == "2 20 0")
        #expect(
            AndroidOpenCaptureWire.info(.init(condition: .intervalTimer, shots: 9, seconds: 90))
                == "1 9 90")
        #expect(AndroidOpenCaptureWire.info(.init(condition: .off, shots: 0, seconds: 0)) == "0 0 0")
        #expect(
            AndroidOpenCaptureWire.info(.init(condition: .other(7), shots: 1, seconds: 0))
                == "7 1 0")
    }
}
