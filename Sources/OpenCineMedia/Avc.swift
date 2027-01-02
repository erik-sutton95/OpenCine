import Foundation

/// H.264 / AVC NAL helpers for Osmo Nano live view. Same UDP 9004 / pktType `0x02`
/// / DJI marker as Pocket HEVC; parameter sets are AVC SPS/PPS (`0x67`/`0x68`),
/// not HEVC VPS/SPS/PPS. Captured 2026-08-18 (`mimo-nano-live-20260818`).
public enum Avc {
    /// AVC NAL unit type: `firstByte & 0x1f`.
    public static func nalType(_ firstByte: UInt8) -> Int { Int(firstByte & 0x1f) }

    public static let nonIdr = 1
    public static let idr = 5
    public static let sei = 6
    public static let sps = 7
    public static let pps = 8
    public static let aud = 9

    public static func isVCL(_ t: Int) -> Bool { (1...5).contains(t) }
    public static func isKeyframeNal(_ t: Int) -> Bool { t == sps || t == pps || t == idr }
}

/// Which live-view codec an Annex-B access unit is. Pocket is HEVC; Nano is AVC.
public enum LiveVideoCodec: Equatable, Sendable {
    case hevc
    case avc
}

public enum LiveVideo {
    /// Configuration alone cannot start a GOP.
    public static func accessUnitCarriesKeyframe(_ annexB: [UInt8], codec: LiveVideoCodec) -> Bool {
        Hevc.nalHeaders(annexB).contains { randomAccess($0, codec: codec) }
    }

    private static func randomAccess(_ first: UInt8, codec: LiveVideoCodec) -> Bool {
        codec == .avc ? Avc.nalType(first) == Avc.idr : Hevc.isIRAP(Hevc.nalType(first))
    }

    /// Classify from a NAL's first byte. Parameter sets are unambiguous;
    /// P-slices and IRAP slices alone are not classified.
    public static func codec(ofNAL firstByte: UInt8) -> LiveVideoCodec? {
        // HEVC param sets are 0x40/0x42/0x44. Nano AVC SPS/PPS are 0x67/0x68
        // (nal_ref_idc=3). Do not use `firstByte & 0x1f`. HEVC IDR_N_LP is 0x28,
        // which is also AVC PPS with nal_ref_idc=1, and that latched Pocket IDRs
        // as AVC (Android then MediaCodec.configure(AVC) threw; WAITING FOR LIVE VIEW).
        // AVC P-slice 0x41 is HEVC type 32 if we only look at `(b>>1)&0x3f`.
        switch firstByte {
        case 0x40, 0x42, 0x44: return .hevc
        case 0x67, 0x68: return .avc
        default: return nil
        }
    }

    public static func detect(nals: [[UInt8]]) -> LiveVideoCodec? {
        for nal in nals {
            guard let first = nal.first, let codec = codec(ofNAL: first) else { continue }
            return codec
        }
        return nil
    }

    public static func detect(annexB: [UInt8]) -> LiveVideoCodec? {
        detect(headers: Hevc.nalHeaders(annexB))
    }

    public static func detect(headers: [UInt8]) -> LiveVideoCodec? {
        headers.lazy.compactMap(codec(ofNAL:)).first
    }

    // A standalone slice is insufficient to configure a stream. For diagnostics before
    // configuration, recognize AVC slice headers that collide with single-layer HEVC.
    // The negotiated codec always takes precedence in an established stream.
    private static func sliceCodec(_ headers: [UInt8]) -> LiveVideoCodec {
        headers.contains { [0x01, 0x21, 0x41, 0x61, 0x25, 0x45, 0x65].contains($0) }
            ? .avc : .hevc
    }

    package struct Facts: Sendable {
        package let detectedCodec: LiveVideoCodec?
        package let parameterSets: [UInt8]?
        package let hasPicture: Bool
        package let randomAccess: Bool
    }

    /// Keep a stream's negotiated codec until parameter sets establish another one.
    package static func classify(_ annexB: [UInt8], streamCodec: LiveVideoCodec?) -> Facts {
        let ranges = Hevc.nalRanges(annexB)
        let headers = ranges.map { annexB[$0.lowerBound] }
        let detected = detect(headers: headers)
        let codec = detected ?? streamCodec ?? sliceCodec(headers)
        var sets: [UInt8] = []
        var picture = false
        var random = false
        for range in ranges {
            let first = annexB[range.lowerBound]
            if self.codec(ofNAL: first) == codec { sets += [0, 0, 0, 1] + annexB[range] }
            if codec == .avc ? Avc.isVCL(Avc.nalType(first)) : Hevc.nalType(first) < 32 {
                picture = true
            }
            if randomAccess(first, codec: codec) { random = true }
        }
        return Facts(
            detectedCodec: detected, parameterSets: sets.isEmpty ? nil : sets,
            hasPicture: picture, randomAccess: random)
    }

    public static func parameterSetAnnexB(_ annexB: [UInt8]) -> [UInt8]? {
        classify(annexB, streamCodec: nil).parameterSets
    }

    /// Distinct NAL types in ascending order, comma separated.
    public static func nalTypeSummary(_ annexB: [UInt8]) -> String {
        let headers = Hevc.nalHeaders(annexB)
        let avc = (detect(headers: headers) ?? sliceCodec(headers)) == .avc
        return Set(headers.map { avc ? Avc.nalType($0) : Hevc.nalType($0) })
            .sorted().map(String.init).joined(separator: ",")
    }

    public static func accessUnitCarriesKeyframe(_ annexB: [UInt8]) -> Bool {
        classify(annexB, streamCodec: nil).randomAccess
    }
}
