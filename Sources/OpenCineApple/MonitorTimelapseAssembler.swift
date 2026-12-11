#if canImport(AVFoundation) && canImport(ImageIO) && !os(watchOS)
    import AVFoundation
    import CoreGraphics
    import CoreVideo
    import Foundation
    import ImageIO
    import OpenCineMedia

    /// Makes a timelapse video from a finished sequence: each shot's file (as the settings' source
    /// picks it) decoded upright, placed by the framing on a black frame, and encoded in order.
    public enum MonitorTimelapseAssembler {
        public enum Failure: Error, Equatable {
            /// No shot had a file that decodes.
            case noFrames
            /// The encoder refused the settings or the file.
            case writer(String)
        }

        /// Writes the video to `url` (MP4 when its extension is `mp4`, else QuickTime) and returns
        /// how many frames it holds. A shot none of whose files decode is left out. Cancelling the
        /// task stops the write and removes the partial file.
        public static func assemble(
            frames: [MonitorTimelapseFrame], settings: MonitorTimelapseSettings, to url: URL,
            progress: @Sendable (Double) -> Void = { _ in }
        ) async throws -> Int {
            try? FileManager.default.removeItem(at: url)
            let size = settings.outputSize
            let type: AVFileType = url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
            let writer: AVAssetWriter
            do { writer = try AVAssetWriter(outputURL: url, fileType: type) } catch {
                throw Failure.writer(error.localizedDescription)
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings(settings))
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
                ])
            guard writer.canAdd(input) else { throw Failure.writer("The encoder refused these settings.") }
            writer.add(input)
            guard writer.startWriting() else {
                throw Failure.writer(writer.error?.localizedDescription ?? "The video could not be started.")
            }
            writer.startSession(atSourceTime: .zero)
            var written = 0
            do {
                for (index, frame) in frames.enumerated() {
                    try Task.checkCancellation()
                    if let image = decode(settings.source.candidates(frame), output: size, framing: settings.framing) {
                        while !input.isReadyForMoreMediaData {
                            try Task.checkCancellation()
                            try await Task.sleep(for: .milliseconds(5))
                        }
                        guard let buffer = render(image, pool: adaptor.pixelBufferPool, output: size, framing: settings.framing),
                            adaptor.append(
                                buffer, withPresentationTime: CMTime(value: CMTimeValue(written),
                                    timescale: CMTimeScale(settings.frameRate)))
                        else { throw Failure.writer(writer.error?.localizedDescription ?? "A frame could not be written.") }
                        written += 1
                    }
                    progress(Double(index + 1) / Double(max(1, frames.count)))
                }
                guard written > 0 else { throw Failure.noFrames }
            } catch {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                throw error
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(settings.frameRate)))
            // The handler form: the async `finishWriting()` overload crashes resuming under the
            // Swift 6 runtime on macOS 26 (see ReviewClip).
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                writer.finishWriting { done.resume() }
            }
            guard writer.status == .completed else {
                try? FileManager.default.removeItem(at: url)
                throw Failure.writer(writer.error?.localizedDescription ?? "The video could not be finished.")
            }
            return written
        }

        static func outputSettings(_ settings: MonitorTimelapseSettings) -> [String: Any] {
            let size = settings.outputSize
            return [
                AVVideoCodecKey: settings.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
                AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: settings.bitsPerSecond,
                    AVVideoExpectedSourceFrameRateKey: settings.frameRate,
                    AVVideoMaxKeyFrameIntervalKey: settings.frameRate,
                ],
            ]
        }

        /// The first candidate that decodes, upright and no larger than its placement needs.
        private static func decode(
            _ candidates: [URL], output: MonitorTimelapseGeometry.Size, framing: MonitorTimelapseFraming
        ) -> CGImage? {
            for url in candidates {
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
                    CGImageSourceGetCount(source) > 0,
                    let upright = uprightSize(source)
                else { continue }
                let rect = MonitorTimelapseGeometry.placement(source: upright, output: output, framing: framing)
                let thumbnail =
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: Int(max(rect.width, rect.height).rounded(.up)),
                    ] as CFDictionary
                if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail) { return image }
            }
            return nil
        }

        /// The image's size once its EXIF orientation is applied.
        private static func uprightSize(_ source: CGImageSource) -> MonitorTimelapseGeometry.Size? {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                width > 0, height > 0
            else { return nil }
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            return (5...8).contains(orientation)
                ? .init(width: height, height: width) : .init(width: width, height: height)
        }

        private static func render(
            _ image: CGImage, pool: CVPixelBufferPool?, output: MonitorTimelapseGeometry.Size,
            framing: MonitorTimelapseFraming
        ) -> CVPixelBuffer? {
            guard let pool else { return nil }
            var created: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created) == kCVReturnSuccess, let buffer = created
            else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard
                let context = CGContext(
                    data: CVPixelBufferGetBaseAddress(buffer), width: output.width, height: output.height,
                    bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: output.width, height: output.height))
            context.interpolationQuality = .high
            let rect = MonitorTimelapseGeometry.placement(
                source: .init(width: image.width, height: image.height), output: output, framing: framing)
            // Core Graphics counts up from the bottom edge; the placement counts down from the top.
            context.draw(
                image,
                in: CGRect(
                    x: rect.x, y: Double(output.height) - rect.y - rect.height, width: rect.width,
                    height: rect.height))
            return buffer
        }
    }
#endif
