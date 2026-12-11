#if canImport(CoreVideo)
    import CoreVideo
    import Foundation

    /// A cheap identity of a captured picture, read from a sparse grid of its luma, so a repeat of
    /// the previous picture can be told from a new one (`CaptureFrameRepeatFilter`).
    ///
    /// A capture device repeats a picture by sending the same buffer contents again, so a repeat
    /// matches exactly. A new camera frame differs at the grid: sensor noise alone changes some of
    /// its 2304 samples. Only a perfectly still, noise-free picture matches itself, and the repeat
    /// filter's keepalive covers that case.
    public enum CaptureFrameFingerprint {
        static let columns = 64
        static let rows = 36

        /// The fingerprint of `frame`, or nil for a pixel layout it does not read (the frame then
        /// always counts as new).
        public static func of(_ frame: CVPixelBuffer) -> UInt64? {
            guard let layout = LumaLayout(CVPixelBufferGetPixelFormatType(frame)) else { return nil }
            CVPixelBufferLockBaseAddress(frame, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            let planar = CVPixelBufferIsPlanar(frame)
            guard
                let base = planar
                    ? CVPixelBufferGetBaseAddressOfPlane(frame, 0)
                    : CVPixelBufferGetBaseAddress(frame)
            else { return nil }
            let width = planar ? CVPixelBufferGetWidthOfPlane(frame, 0) : CVPixelBufferGetWidth(frame)
            let height =
                planar ? CVPixelBufferGetHeightOfPlane(frame, 0) : CVPixelBufferGetHeight(frame)
            let rowBytes =
                planar
                ? CVPixelBufferGetBytesPerRowOfPlane(frame, 0) : CVPixelBufferGetBytesPerRow(frame)
            guard width > 0, height > 0 else { return nil }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            // FNV-1a over the sampled luma bytes.
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for row in 0..<rows {
                let y = (row * 2 + 1) * height / (rows * 2)
                for column in 0..<columns {
                    let x = (column * 2 + 1) * width / (columns * 2)
                    let offset = y * rowBytes + x * layout.stride + layout.offset
                    for byte in 0..<layout.width {
                        hash = (hash ^ UInt64(bytes[offset + byte])) &* 0x100_0000_01b3
                    }
                }
            }
            return hash
        }

        /// Where one pixel's luma lies in the first plane (or the only one).
        private struct LumaLayout {
            /// Bytes from one pixel to the next.
            let stride: Int
            /// Bytes from a pixel's start to its luma.
            let offset: Int
            /// Bytes of luma per pixel.
            let width: Int

            init?(_ format: OSType) {
                switch format {
                case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                    kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
                    kCVPixelFormatType_422YpCbCr8BiPlanarFullRange:
                    (stride, offset, width) = (1, 0, 1)
                case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                    kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                    kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
                    kCVPixelFormatType_422YpCbCr10BiPlanarFullRange:
                    (stride, offset, width) = (2, 0, 2)
                // 2vuy: Cb Y0 Cr Y1.
                case kCVPixelFormatType_422YpCbCr8: (stride, offset, width) = (2, 1, 1)
                // yuvs: Y0 Cb Y1 Cr.
                case kCVPixelFormatType_422YpCbCr8_yuvs: (stride, offset, width) = (2, 0, 1)
                // BGRA: the green byte stands in for luma.
                case kCVPixelFormatType_32BGRA: (stride, offset, width) = (4, 1, 1)
                default: return nil
                }
            }
        }
    }
#endif
