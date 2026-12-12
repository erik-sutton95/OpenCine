#if canImport(CoreVideo)
    import CoreVideo
    import Testing

    @testable import OpenCineApple

    /// A repeated capture buffer matches; a new picture, or one that only differs by noise,
    /// does not.
    @Suite struct CaptureFrameFingerprintTests {
        private static func frame(
            _ format: OSType, width: Int = 1920, height: Int = 1080,
            fill: (_ x: Int, _ y: Int) -> UInt8
        ) throws -> CVPixelBuffer {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(nil, width, height, format, nil, &buffer)
            let frame = try #require(status == kCVReturnSuccess ? buffer : nil)
            CVPixelBufferLockBaseAddress(frame, [])
            defer { CVPixelBufferUnlockBaseAddress(frame, []) }
            let planar = CVPixelBufferIsPlanar(frame)
            let base = try #require(
                planar
                    ? CVPixelBufferGetBaseAddressOfPlane(frame, 0) : CVPixelBufferGetBaseAddress(frame))
            let rowBytes =
                planar
                ? CVPixelBufferGetBytesPerRowOfPlane(frame, 0) : CVPixelBufferGetBytesPerRow(frame)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<rowBytes { bytes[y * rowBytes + x] = fill(x, y) }
            }
            return frame
        }

        @Test(arguments: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_422YpCbCr8,
            kCVPixelFormatType_422YpCbCr8_yuvs,
            kCVPixelFormatType_32BGRA,
        ])
        func aRepeatMatchesAndANewPictureDoesNot(format: OSType) throws {
            let picture = try Self.frame(format) { x, y in UInt8((x * 7 + y * 13) & 0xFF) }
            let repeated = try Self.frame(format) { x, y in UInt8((x * 7 + y * 13) & 0xFF) }
            // One grain of noise per region, as a new sensor frame of a still scene carries.
            let noisy = try Self.frame(format) { x, y in
                UInt8((x * 7 + y * 13 + ((x / 30 + y / 30) % 3 == 0 ? 1 : 0)) & 0xFF)
            }
            let first = try #require(CaptureFrameFingerprint.of(picture))
            #expect(CaptureFrameFingerprint.of(repeated) == first)
            #expect(CaptureFrameFingerprint.of(noisy) != first)
        }

        @Test func anUnknownLayoutHasNoFingerprint() throws {
            let frame = try Self.frame(kCVPixelFormatType_64RGBAHalf, width: 64, height: 36) { _, _ in 0 }
            #expect(CaptureFrameFingerprint.of(frame) == nil)
        }
    }
#endif
