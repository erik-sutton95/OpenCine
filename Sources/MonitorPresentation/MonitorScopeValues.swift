import Foundation

public enum MonitorWaveformMode: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case luma = "Luma"
    case rgb = "RGB"
    public var id: String { rawValue }
}

public enum MonitorParadeMode: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case rgb = "RGB"
    case yrgb = "YRGB"
    public var id: String { rawValue }
    public var laneCount: Int { self == .yrgb ? 4 : 3 }
}

public enum MonitorVectorscopeZoom: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case x1 = "1x"
    case x2 = "2x"
    case x4 = "4x"
    public var id: String { rawValue }
    public var gain: Double {
        switch self { case .x1: 1; case .x2: 2; case .x4: 4 }
    }
}

public struct MonitorScopeGuides: Codable, Equatable, Sendable {
    public var clip: Bool
    public var crush: Bool
    public var middle: Bool
    public static let `default` = Self()
    public init(clip: Bool = true, crush: Bool = true, middle: Bool = true) {
        self.clip = clip; self.crush = crush; self.middle = middle
    }
}

/// One faint calibration band on the histogram's 0 to 100 level axis (#469): the same references
/// the waveform's guide lines mark. Kotlin twin: `MonitorScopeCalibrationBand` in `:monitor-ui`.
public struct MonitorScopeCalibrationBand: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case crush, clip, middle }
    public var kind: Kind
    public var lowerIRE: Double
    public var upperIRE: Double
    public init(kind: Kind, lowerIRE: Double, upperIRE: Double) {
        self.kind = kind; self.lowerIRE = lowerIRE; self.upperIRE = upperIRE
    }
}

extension MonitorScopeGuides {
    /// Safe crush and safe clip sit this far inside 0 and 100: the waveform's dashed 5 / 95.
    public static let safeBorderIRE = 5.0
    /// Half the width of the histogram's middle grey band.
    public static let middleBandHalfWidthIRE = 1.5

    /// The bands a calibrated histogram shades for the guides that are on: safe crush (0 to 5),
    /// safe clip (95 to 100) and middle grey (its level plus or minus 1.5), kept on the axis.
    public func calibrationBands(middleGrayIRE: Double) -> [MonitorScopeCalibrationBand] {
        var bands: [MonitorScopeCalibrationBand] = []
        if crush { bands.append(.init(kind: .crush, lowerIRE: 0, upperIRE: Self.safeBorderIRE)) }
        if clip { bands.append(.init(kind: .clip, lowerIRE: 100 - Self.safeBorderIRE, upperIRE: 100)) }
        if middle {
            bands.append(
                .init(
                    kind: .middle,
                    lowerIRE: min(100, max(0, middleGrayIRE - Self.middleBandHalfWidthIRE)),
                    upperIRE: min(100, max(0, middleGrayIRE + Self.middleBandHalfWidthIRE))))
        }
        return bands
    }
}

/// How strongly a scope panel's glass plate (blur and tint together) covers the picture (#469).
/// One setting for the waveform, parade, vectorscope and histogram; their traces, graticule and
/// title always draw at full strength. Saved as its percentage. Kotlin twin: `MonitorScopeOpacity`
/// in `:monitor-ui`.
public enum MonitorScopeOpacity: Int, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case percent100 = 100
    case percent75 = 75
    case percent50 = 50
    case percent35 = 35

    public static let `default` = Self.percent100
    public var id: Int { rawValue }
    /// The plate's opacity, 0 to 1.
    public var fraction: Double { Double(rawValue) / 100 }
    public var label: String { "\(rawValue)%" }

    /// A saved percentage; missing or unknown is 100%.
    public static func fromPersisted(_ raw: Int?) -> Self {
        raw.flatMap(Self.init(rawValue:)) ?? .default
    }
}
