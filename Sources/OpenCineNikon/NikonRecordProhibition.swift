import OpenCineCameraVocabulary

/// Decodes MovieRecProhibitionCondition (`0xD0A4`, UINT32 bit field, 0 = recording allowed) into
/// the shared `RecordBlock` reasons, per body: the bit layout differs between generations and
/// reserved bits are ignored. The value is only defined while live view runs (Nikon MTP spec), so
/// callers read it during live view, never from the connect probe.
///
/// Bit layout per body, from each body's Nikon MTP spec (Remote SDK 2.1):
/// - every Z body: bit0 no card, bit1 card access error, bit2 card not formatted, bit3 card full,
///   bit9 buffer still writing, bit10 already recording, bit12 live view enlarged, bit13 photo
///   mode, bit14 not in application mode;
/// - all but Z 6 and Z 7 (first generation): bit11 card protected;
/// - Z 6 and Z 7: bit15 log output on, bit16 waiting for external-recorder sync with no card;
/// - Z 6II and Z 7II: bit15 log output on, bit17 10-bit HDMI output under heavy load;
/// - all but Z 6, Z 7 and Z 50: bit18 sequence error, bit19 lens warning or error;
/// - ZR, Z 9, Z 8, Z6III and Z5II: bit20 a codec the card cannot take (SD or FAT32).
/// An unknown body decodes the bits every current body shares (0 to 3, 9 to 14, 18, 19).
public enum NikonRecordProhibition {
    /// The reasons `raw` names for the camera called `cameraName`, most actionable first.
    public static func blocks(_ raw: UInt32, cameraName: String?) -> [RecordBlock] {
        let layout = layout(cameraName: cameraName)
        let named = layout.filter { raw & (1 << $0.bit) != 0 }.map(\.block)
        return RecordBlock.allCases.filter(named.contains)
    }

    /// Why a refused `StartMovieRecInCard` did not start: the prohibition read right after the
    /// refusal when it names a reason, otherwise the response code. Never empty.
    public static func startRefusal(
        response: PTPResponseCode?, prohibition: UInt32?, cameraName: String?
    ) -> [RecordBlock] {
        if let prohibition {
            let named = blocks(prohibition, cameraName: cameraName)
            if !named.isEmpty { return named }
        }
        switch response {
        case .deviceBusy?, .bulbReleaseBusy?, .silentReleaseBusy?, .movieFrameReleaseBusy?:
            return [.cameraBusy]
        case .notLiveView?: return [.liveViewOff]
        case .accessDenied?: return [.notAllowedNow]
        default: return [.refused]
        }
    }

    private typealias Bit = (bit: UInt32, block: RecordBlock)

    private static let common: [Bit] = [
        (0, .noCard), (1, .cardError), (2, .cardUnformatted), (3, .cardFull), (9, .stillWriting),
        (10, .alreadyRecording), (12, .liveViewZoomed), (13, .photoMode), (14, .remoteNotAllowed),
    ]
    private static let cardProtected: [Bit] = [(11, .cardWriteProtected)]
    private static let sequenceAndLens: [Bit] = [(18, .sequenceError), (19, .lensError)]
    private static let codecCard: [Bit] = [(20, .codecNeedsFasterCard)]

    private static func layout(cameraName: String?) -> [Bit] {
        let token = cameraName.flatMap { ZCameraBodyGeneration.matchedToken(fromCameraName: $0) }?
            .token
        switch token {
        case "Z6", "Z7":
            return common + [(15, .logOutputOn), (16, .waitingForRecorder)]
        case "Z6II", "Z7II":
            return common + cardProtected + [(15, .logOutputOn), (17, .hdmiOverload)]
                + sequenceAndLens
        case "Z50":
            return common + cardProtected
        case "ZR", "Z9", "Z8", "Z6III", "Z5II":
            return common + cardProtected + sequenceAndLens + codecCard
        default:
            return common + cardProtected + sequenceAndLens
        }
    }
}

extension RecordInterruption {
    /// MovieRecordInterrupted (`0xC105`) parameter 1: 2 is a low-speed card error, 1 and any
    /// other value a camera error (Nikon MTP spec, ZR).
    public init(nikonErrorCode: UInt32?) {
        self = nikonErrorCode == 2 ? .cardTooSlow : .cameraError
    }
}
