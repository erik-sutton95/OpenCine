import Testing

@testable import OpenCineApple

/// The format a capture device is run at: the existing resolution pick, then the camera's own
/// frame rate when the device offers it (S10-016, S14-004).
@Suite struct UVCCaptureFormatPolicyTests {
    private static func format(_ width: Int, _ height: Int, _ rates: Double...)
        -> UVCCaptureFormatOption
    {
        UVCCaptureFormatOption(
            width: width, height: height, frameRateRanges: rates.map { $0...$0 })
    }

    /// A dongle like the measured UGREEN: 4K at 30 and below, 1080p up to 60, a DCI mode, a
    /// 1440p mode its scaler invents, and slideshow rates.
    private static let dongle: [UVCCaptureFormatOption] = [
        format(4096, 2160, 30, 25, 24),
        format(3840, 2160, 30, 25, 24),
        format(2560, 1440, 30),
        format(1920, 1080, 60, 50, 30, 25, 24),
        format(1280, 720, 60, 50, 30),
        format(640, 480, 10),
    ]

    @Test func withoutACameraRateTheResolutionPickIsUnchanged() throws {
        let choice = try #require(UVCCaptureFormatPolicy.automatic(Self.dongle, sourceFrameRate: nil))
        #expect(choice.formatIndex == 1)
        #expect(choice.mode == UVCCaptureMode(width: 3840, height: 2160, framesPerSecond: 30))
        // The device keeps its own frame duration for the format, as before.
        #expect(choice.framesPerSecond == nil)
        #expect(!choice.matchesSourceRate)
    }

    @Test func theCameraRateRunsTheCaptureWhenTheFormatOffersIt() throws {
        let choice = try #require(UVCCaptureFormatPolicy.automatic(Self.dongle, sourceFrameRate: 25))
        #expect(choice.mode == UVCCaptureMode(width: 3840, height: 2160, framesPerSecond: 25))
        #expect(choice.framesPerSecond == 25)
        #expect(choice.matchesSourceRate)
    }

    /// A body's "24p" is 23.976 on the wire; a device listing 24 carries it, one listing both
    /// runs the closer rate.
    @Test func aRateWithinTheNTSCOffsetMatches() throws {
        let exact = try #require(
            UVCCaptureFormatPolicy.automatic(
                [Self.format(1920, 1080, 60, 24)], sourceFrameRate: 24_000.0 / 1_001))
        #expect(exact.framesPerSecond == 24)
        let both = try #require(
            UVCCaptureFormatPolicy.automatic(
                [Self.format(1920, 1080, 60, 24, 24_000.0 / 1_001)],
                sourceFrameRate: 24_000.0 / 1_001))
        #expect(both.framesPerSecond == 24_000.0 / 1_001)
    }

    /// Below the usable rate the old filter dropped a 23.976-only mode; it is a monitor rate.
    @Test func aFilmRateOnlyFormatIsStillUsable() throws {
        let choice = try #require(
            UVCCaptureFormatPolicy.automatic(
                [Self.format(1920, 1080, 24_000.0 / 1_001), Self.format(1280, 720, 60)],
                sourceFrameRate: nil))
        #expect(choice.mode.height == 1080)
    }

    /// A whole multiple repeats every frame the same number of times, which the repeat filter
    /// removes; the plain rate is still preferred.
    @Test func aWholeMultipleCarriesTheCameraRateWhenThePlainRateIsMissing() throws {
        let choice = try #require(
            UVCCaptureFormatPolicy.automatic(
                [Self.format(1920, 1080, 60, 50)], sourceFrameRate: 25))
        #expect(choice.framesPerSecond == 50)
        #expect(choice.matchesSourceRate)
        let plain = try #require(
            UVCCaptureFormatPolicy.automatic(
                [Self.format(1920, 1080, 60, 50, 25)], sourceFrameRate: 25))
        #expect(plain.framesPerSecond == 25)
    }

    @Test func aCameraRateTheDeviceCannotCarryFallsBackToTheResolutionPick() throws {
        let choice = try #require(
            UVCCaptureFormatPolicy.automatic(Self.dongle, sourceFrameRate: 120))
        #expect(choice.formatIndex == 1)
        #expect(choice.framesPerSecond == nil)
        #expect(!choice.matchesSourceRate)
    }

    /// A continuous range runs the camera's exact rate.
    @Test func aContinuousRangeRunsTheExactRate() throws {
        let choice = try #require(
            UVCCaptureFormatPolicy.automatic(
                [UVCCaptureFormatOption(width: 1920, height: 1080, frameRateRanges: [5...60])],
                sourceFrameRate: 30_000.0 / 1_001))
        #expect(choice.framesPerSecond == 30_000.0 / 1_001)
    }

    /// The same resolution listed twice (MJPEG and uncompressed): the one that carries the
    /// camera's rate wins over the faster one that does not.
    @Test func theEncodingThatCarriesTheRateWins() throws {
        let choice = try #require(
            UVCCaptureFormatPolicy.automatic(
                [Self.format(1920, 1080, 60), Self.format(1920, 1080, 30, 25)],
                sourceFrameRate: 25))
        #expect(choice.formatIndex == 1)
        #expect(choice.framesPerSecond == 25)
    }

    @Test func aRequestedModeMustBeOffered() throws {
        let choice = try #require(
            UVCCaptureFormatPolicy.requested(
                UVCCaptureMode(width: 1920, height: 1080, framesPerSecond: 50), in: Self.dongle))
        #expect(choice.formatIndex == 3)
        #expect(choice.framesPerSecond == 50)
        #expect(
            UVCCaptureFormatPolicy.requested(
                UVCCaptureMode(width: 1920, height: 1080, framesPerSecond: 120), in: Self.dongle)
                == nil)
    }

    /// The operator's list: every usable mode once, largest first, fastest first.
    @Test func offeredModesListEachUsableModeOnce() {
        let modes = UVCCaptureFormatPolicy.offeredModes(
            Self.dongle + [Self.format(1920, 1080, 60)])
        #expect(modes.first == UVCCaptureMode(width: 4096, height: 2160, framesPerSecond: 30))
        #expect(modes.filter { $0.width == 1920 }.map(\.framesPerSecond) == [60, 50, 30, 25, 24])
        #expect(!modes.contains { $0.height == 480 })
        #expect(Set(modes).count == modes.count)
    }

    @Test func aContinuousRangeOffersTheStandardRatesInside() {
        let modes = UVCCaptureFormatPolicy.offeredModes(
            [UVCCaptureFormatOption(width: 1920, height: 1080, frameRateRanges: [20...30])])
        #expect(
            modes.map(\.framesPerSecond)
                == [30, 30_000.0 / 1_001, 25, 24, 24_000.0 / 1_001])
    }

    /// A remembered mode survives a relaunch through its stored text.
    @Test func modesRoundTripThroughStorage() throws {
        for mode in [
            UVCCaptureMode(width: 1920, height: 1080, framesPerSecond: 60),
            UVCCaptureMode(width: 3840, height: 2160, framesPerSecond: 24_000.0 / 1_001),
        ] {
            let restored = try #require(UVCCaptureMode(storageValue: mode.storageValue))
            #expect(restored.width == mode.width && restored.height == mode.height)
            #expect(abs(restored.framesPerSecond - mode.framesPerSecond) < 0.001)
        }
        #expect(UVCCaptureMode(width: 1920, height: 1080, framesPerSecond: 60).storageValue
            == "1920x1080@60")
        for bad in ["", "1920x1080", "x@60", "1920x1080@0", "0x1080@60", "1920x1080@nan"] {
            #expect(UVCCaptureMode(storageValue: bad) == nil, "\(bad)")
        }
    }
}
