import Testing

@testable import OpenCineNikon

/// A cable has bandwidth to spare, so a USB-C setup nobody has tuned starts at the Fine grade.
/// The access point keeps its Fast start; every other path keeps the operator's seed.
@Test func anUntunedUSBCSetupStartsAtTheFineGrade() {
    for seed in LiveViewQualityBias.allCases {
        #expect(SetupStreamSettings.qualityBias(stored: nil, pathKind: .usbC, seed: seed) == .detail)
    }
}

@Test func onlyTheAccessPointAndTheCableOverrideTheSeed() {
    for kind in CameraPath.Kind.allCases {
        let resolved = SetupStreamSettings.qualityBias(stored: nil, pathKind: kind, seed: .balanced)
        switch kind {
        case .cameraAccessPoint: #expect(resolved == .latency)
        case .usbC: #expect(resolved == .detail)
        default: #expect(resolved == .balanced, "\(kind)")
        }
    }
    #expect(SetupStreamSettings.qualityBias(stored: nil, pathKind: nil, seed: .balanced) == .balanced)
}

@Test func aStoredBiasStillWinsOnTheCable() {
    for stored in LiveViewQualityBias.allCases {
        #expect(
            SetupStreamSettings.qualityBias(stored: stored, pathKind: .usbC, seed: .balanced)
                == stored)
    }
}

/// The frame size is the same on every path, the cable included: XGA everywhere.
@Test func theCableDoesNotChangeTheFrameSize() {
    for seed in LiveViewStreamPreset.allCases {
        #expect(SetupStreamSettings.streamPreset(stored: nil, pathKind: .usbC, seed: seed) == seed)
    }
}

/// Nikon MTP spec (Z50): LiveViewImageCompression accepts only 0 Basic, 2 Normal and 4 Fine,
/// so the quality-priority bytes 1, 3 and 5 are refused there. A refused byte steps to the
/// size-priority byte of the SAME grade, which every body accepts.
@Test func aRefusedCompressionStepsToTheSameGradesSizePriorityByte() {
    #expect(LiveViewQualityBias.compressionFallback(afterRefusing: 5) == 4)
    #expect(LiveViewQualityBias.compressionFallback(afterRefusing: 3) == 2)
    #expect(LiveViewQualityBias.compressionFallback(afterRefusing: 1) == 0)
    for byte: UInt8 in [0, 2, 4, 6, 255] {
        #expect(LiveViewQualityBias.compressionFallback(afterRefusing: byte) == nil)
    }
}

@Test func everyBiasReachesAByteTheZ50AcceptsInAtMostOneStep() {
    let z50Accepts: Set<UInt8> = [0, 2, 4]
    for bias in LiveViewQualityBias.allCases {
        let requested = bias.liveViewImageCompression
        let landed =
            z50Accepts.contains(requested)
            ? requested : LiveViewQualityBias.compressionFallback(afterRefusing: requested)
        #expect(landed.map(z50Accepts.contains) == true, "\(bias)")
    }
}
