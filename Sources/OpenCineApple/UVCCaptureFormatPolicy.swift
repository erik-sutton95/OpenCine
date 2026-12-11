#if canImport(Foundation)
    import Foundation

    /// One format a capture device advertises: its frame size and the rates it runs at.
    ///
    /// A value copy of `AVCaptureDevice.Format`, so the choice below is decided and tested without
    /// a device. A UVC device usually lists discrete rates, each range a single rate.
    public struct UVCCaptureFormatOption: Equatable, Sendable {
        public let width: Int
        public let height: Int
        /// Supported rates in frames per second, each as a closed range.
        public let frameRateRanges: [ClosedRange<Double>]

        public init(width: Int, height: Int, frameRateRanges: [ClosedRange<Double>]) {
            self.width = width
            self.height = height
            self.frameRateRanges = frameRateRanges
        }

        /// The fastest rate the format runs at, 0 when it lists none.
        public var maximumFrameRate: Double { frameRateRanges.map(\.upperBound).max() ?? 0 }

        var pixels: Int { width * height }
    }

    /// The format and rate a capture session runs at.
    public struct UVCCaptureFormatChoice: Equatable, Sendable {
        /// Index of the chosen format in the options it was chosen from.
        public let formatIndex: Int
        /// The mode the session runs: the format's size, at `framesPerSecond` when set, else at
        /// the format's fastest rate.
        public let mode: UVCCaptureMode
        /// The rate to set on the device, or nil to leave the device's own frame duration for the
        /// format (the automatic pick without a known camera rate).
        public let framesPerSecond: Double?
        /// Whether the rate carries the camera's own frame rate (once, or as a whole multiple
        /// whose repeats the repeat filter drops).
        public let matchesSourceRate: Bool

        public init(
            formatIndex: Int, mode: UVCCaptureMode, framesPerSecond: Double?,
            matchesSourceRate: Bool
        ) {
            self.formatIndex = formatIndex
            self.mode = mode
            self.framesPerSecond = framesPerSecond
            self.matchesSourceRate = matchesSourceRate
        }
    }

    /// Which format and rate a UVC capture device runs at (S10-014, S10-016, S14-004).
    ///
    /// The automatic pick keeps the resolution rules the capture source has always used, and then
    /// runs the camera's own frame rate when the chosen resolution offers it: a capture rate that
    /// matches the signal delivers each camera frame once, instead of repeating some of them on
    /// the faster rate the device would otherwise run (judder) and reading mid-frame (tearing).
    public enum UVCCaptureFormatPolicy {
        /// Below this a format is a slideshow, not a monitor feed. Film rate (23.976) counts.
        public static let minimumUsableFrameRate = 24.0

        /// How far two rates may differ and still be the same rate: covers the 1000/1001 offset
        /// between a body's nominal "24p" and the 23.976 it outputs, and nothing wider.
        public static let rateTolerance = 0.002

        /// Frame heights to prefer when the incoming signal's own resolution is unknowable.
        ///
        /// AVFoundation exposes what the device can send over USB but never what it locked on
        /// HDMI, and capturing ABOVE the input resolution is pure upscale: it spends bandwidth on
        /// pixels that carry no detail the device ever received, and on a compressed format it
        /// takes bits away from the pixels that do. A device's largest mode is therefore only its
        /// best mode when the input is at least that large: the UGREEN's 2560x1440 is a genuine
        /// mode of its (spec: capture up to 2K@30) yet the wrong choice while the camera feeds it
        /// 1080p. Preferring broadcast standards lands on the input's own resolution in the
        /// common cases. It stays a heuristic: the operator who knows their own signal chain
        /// picks the mode explicitly. [verify-on-HW]
        public static let preferredCaptureHeights = [2160, 1080, 720]

        /// Rates a continuous range offers in the operator's list.
        static let standardRates: [Double] = [
            24_000.0 / 1_001, 24, 25, 30_000.0 / 1_001, 30, 48_000.0 / 1_001, 48, 50,
            60_000.0 / 1_001, 60,
        ]

        /// The largest whole multiple of the camera's rate a capture may run at to carry it.
        static let maximumRateMultiple = 4

        /// True for a 16:9 frame: the shape a camera's HDMI output actually is, as opposed to the
        /// DCI (256:135) modes a 4K-capable link also advertises.
        public static func isBroadcastShaped(width: Int, height: Int) -> Bool {
            guard width > 0, height > 0 else { return false }
            let aspect = Double(width) / Double(height)
            return abs(aspect / (16.0 / 9.0) - 1) <= 0.02
        }

        /// The automatic pick: the resolution rules, then `sourceFrameRate` (the camera's movie
        /// rate, nil when unknown) when the chosen resolution can carry it. Nil when the device
        /// lists no formats.
        ///
        /// Resolution, three filters in order, because each one alone picks wrongly on real
        /// hardware: usable frame rate (a dongle advertises the resolutions it accepts on HDMI,
        /// not the ones it can push down USB), then a natively produced resolution (it also
        /// advertises sizes its scaler invents), then a 16:9 shape (a DCI mode makes a cheap link
        /// crop a 16:9 signal), then the largest of what survives. Devices list the same
        /// resolution twice (MJPEG and uncompressed), so the rate tiebreak lands on whichever
        /// encoding the device can sustain, and on the one that carries the camera's rate.
        public static func automatic(
            _ options: [UVCCaptureFormatOption], sourceFrameRate: Double?
        ) -> UVCCaptureFormatChoice? {
            let indexed = Array(options.enumerated())
            let usable = indexed.filter { isUsable($0.element.maximumFrameRate) }
            let candidates = usable.isEmpty ? indexed : usable
            let preferred = candidates.filter {
                preferredCaptureHeights.contains($0.element.height)
            }
            let pool = preferred.isEmpty ? candidates : preferred
            let signalShaped = pool.filter {
                isBroadcastShaped(width: $0.element.width, height: $0.element.height)
            }
            let shaped = signalShaped.isEmpty ? pool : signalShaped
            guard
                let best = shaped.max(by: { lhs, rhs in
                    lhs.element.pixels == rhs.element.pixels
                        ? lhs.element.maximumFrameRate < rhs.element.maximumFrameRate
                        : lhs.element.pixels < rhs.element.pixels
                })
            else { return nil }
            if let sourceFrameRate,
                let carried = carrying(
                    sourceFrameRate,
                    among: shaped.filter {
                        $0.element.width == best.element.width
                            && $0.element.height == best.element.height
                    })
            {
                return carried
            }
            return UVCCaptureFormatChoice(
                formatIndex: best.offset,
                mode: UVCCaptureMode(
                    width: best.element.width, height: best.element.height,
                    framesPerSecond: best.element.maximumFrameRate),
                framesPerSecond: nil, matchesSourceRate: false)
        }

        /// The format that runs `mode`, or nil when the device does not offer it.
        public static func requested(_ mode: UVCCaptureMode, in options: [UVCCaptureFormatOption])
            -> UVCCaptureFormatChoice?
        {
            guard mode.width > 0, mode.height > 0 else { return nil }
            for (index, option) in options.enumerated()
            where option.width == mode.width && option.height == mode.height {
                if let rate = rate(carrying: mode.framesPerSecond, in: option.frameRateRanges) {
                    return UVCCaptureFormatChoice(
                        formatIndex: index,
                        mode: UVCCaptureMode(
                            width: mode.width, height: mode.height, framesPerSecond: rate),
                        framesPerSecond: rate, matchesSourceRate: false)
                }
            }
            return nil
        }

        /// Every usable mode the device offers, once: largest first, then fastest first. A
        /// continuous range offers the standard rates inside it and its fastest rate.
        public static func offeredModes(_ options: [UVCCaptureFormatOption]) -> [UVCCaptureMode] {
            var modes: [UVCCaptureMode] = []
            for option in options where option.width > 0 && option.height > 0 {
                for range in option.frameRateRanges {
                    let rates =
                        range.lowerBound == range.upperBound
                        ? [range.upperBound]
                        : standardRates.filter(range.contains) + [range.upperBound]
                    for rate in rates where isUsable(rate) {
                        let mode = UVCCaptureMode(
                            width: option.width, height: option.height, framesPerSecond: rate)
                        if !modes.contains(where: { $0.isSameMode(as: mode) }) {
                            modes.append(mode)
                        }
                    }
                }
            }
            return modes.sorted { lhs, rhs in
                if lhs.height != rhs.height { return lhs.height > rhs.height }
                if lhs.width != rhs.width { return lhs.width > rhs.width }
                return lhs.framesPerSecond > rhs.framesPerSecond
            }
        }

        static func isUsable(_ rate: Double) -> Bool {
            rate.isFinite && rate >= minimumUsableFrameRate * (1 - rateTolerance)
        }

        /// Among same-size formats, the one whose rate carries `source` with the fewest repeats,
        /// then the fastest format (the encoding the device sustains).
        private static func carrying(
            _ source: Double, among formats: [EnumeratedSequence<[UVCCaptureFormatOption]>.Element]
        ) -> UVCCaptureFormatChoice? {
            guard source.isFinite, source > 0 else { return nil }
            for multiple in 1...maximumRateMultiple {
                let target = source * Double(multiple)
                let matches = formats.compactMap { format -> (Int, UVCCaptureFormatOption, Double)? in
                    rate(carrying: target, in: format.element.frameRateRanges).map {
                        (format.offset, format.element, $0)
                    }
                }
                guard
                    let best = matches.max(by: {
                        $0.1.maximumFrameRate < $1.1.maximumFrameRate
                    })
                else { continue }
                return UVCCaptureFormatChoice(
                    formatIndex: best.0,
                    mode: UVCCaptureMode(
                        width: best.1.width, height: best.1.height, framesPerSecond: best.2),
                    framesPerSecond: best.2, matchesSourceRate: true)
            }
            return nil
        }

        /// The rate to run so a range carries `target`: the target itself inside a range, a
        /// range's own rate within the tolerance, the closest when several qualify.
        static func rate(carrying target: Double, in ranges: [ClosedRange<Double>]) -> Double? {
            guard target.isFinite, target > 0 else { return nil }
            let slack = target * rateTolerance
            return
                ranges
                .filter {
                    $0.lowerBound.isFinite && $0.upperBound.isFinite
                        && $0.lowerBound - slack <= target && target <= $0.upperBound + slack
                }
                .map { min(max(target, $0.lowerBound), $0.upperBound) }
                .min { abs($0 - target) < abs($1 - target) }
        }
    }

    extension UVCCaptureMode {
        /// The mode as stored text, `1920x1080@59.94`: survives a relaunch and reads in a log.
        public var storageValue: String {
            let rate = (framesPerSecond * 1_000).rounded() / 1_000
            let text =
                rate == rate.rounded() ? String(Int(rate)) : String(format: "%.3f", rate)
                    .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            return "\(width)x\(height)@\(text)"
        }

        /// A mode from `storageValue`; nil for anything that is not a usable mode.
        public init?(storageValue: String) {
            let sizeAndRate = storageValue.split(separator: "@", omittingEmptySubsequences: false)
            guard sizeAndRate.count == 2 else { return nil }
            let size = sizeAndRate[0].split(separator: "x", omittingEmptySubsequences: false)
            guard size.count == 2, let width = Int(size[0]), let height = Int(size[1]),
                let rate = Double(sizeAndRate[1]), width > 0, height > 0, rate.isFinite, rate > 0
            else { return nil }
            self.init(width: width, height: height, framesPerSecond: rate)
        }

        /// The same size at the same rate, to the thousandth of a frame per second that
        /// `storageValue` keeps: 29.97 and 30 stay two modes.
        public func isSameMode(as other: UVCCaptureMode) -> Bool {
            width == other.width && height == other.height
                && abs(framesPerSecond - other.framesPerSecond) < 0.001
        }
    }
#endif
