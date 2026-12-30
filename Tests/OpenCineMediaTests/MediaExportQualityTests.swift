import OpenCineMedia
import Testing

@Suite struct MediaExportQualityTests {
    @Test func aChangedPictureIsNeverTheOriginal() {
        #expect(MediaExportQuality.original.encoding(changesPicture: false) == .original)
        #expect(MediaExportQuality.original.encoding(changesPicture: true) == .high)
        #expect(MediaExportQuality.low.encoding(changesPicture: true) == .low)
    }

    @Test func levelsStepDownFromTheClipsOwnBitRate() {
        // 4K at 100 Mbps, 30 fps.
        #expect(MediaExportQuality.high.videoBitRate(source: 100e6, framesPerSecond: 30) == 100e6)
        #expect(MediaExportQuality.medium.videoBitRate(source: 100e6, framesPerSecond: 30) == 50e6)
        #expect(MediaExportQuality.low.videoBitRate(source: 100e6, framesPerSecond: 30) == 12e6)
        #expect(MediaExportQuality.low.videoBitRate(source: 100e6, framesPerSecond: 60) == 18e6)
        // A clip that is already small never grows, and the levels keep their order.
        #expect(MediaExportQuality.low.videoBitRate(source: 30e6, framesPerSecond: 60) == 7.5e6)
    }

    @Test func lowFitsFullHDInEveryShape() {
        #expect(MediaExportQuality.low.rasterSize(width: 3840, height: 2160) == (1920, 1080))
        #expect(MediaExportQuality.low.rasterSize(width: 2160, height: 3840) == (1080, 1920))
        #expect(MediaExportQuality.low.rasterSize(width: 3840, height: 2880) == (1440, 1080))
        #expect(MediaExportQuality.low.rasterSize(width: 1920, height: 1080) == (1920, 1080))
        #expect(MediaExportQuality.low.rasterSize(width: 1280, height: 720) == (1280, 720))
        #expect(MediaExportQuality.medium.rasterSize(width: 3840, height: 2160) == (3840, 2160))
    }

    @Test func estimatesFollowTheSourceAndStayUnknownWhenItIs() {
        // 10 s at 100 Mbps.
        let bytes: UInt64 = 125_000_000
        func estimate(_ quality: MediaExportQuality) -> UInt64? {
            quality.estimatedBytes(source: bytes, seconds: 10, framesPerSecond: 30)
        }
        #expect(estimate(.original) == bytes)
        #expect(estimate(.high) == bytes)
        #expect(estimate(.medium) == bytes / 2)
        #expect(estimate(.low) == 15_000_000)
        #expect(MediaExportQuality.low.estimatedBytes(source: bytes, seconds: 0, framesPerSecond: 30) == nil)
        #expect(MediaExportQuality.original.estimatedBytes(source: 0, seconds: 10, framesPerSecond: 30) == nil)
    }
}
