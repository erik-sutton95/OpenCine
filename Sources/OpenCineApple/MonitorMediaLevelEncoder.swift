#if canImport(AVFoundation) && canImport(CoreImage) && !os(watchOS)
    import AVFoundation
    import CoreImage
    import CoreVideo
    import Foundation
    import OpenCineMedia
    import VideoToolbox

    /// Encodes one clip again as HEVC at a chosen level, with or without a look. A 10-bit clip
    /// stays 10-bit (Main10) from decoder to encoder. Frame times, picture size (except Low),
    /// orientation, color tags, movie metadata, timecode and every audio track carry over.
    enum MonitorMediaLevelEncoder {
        typealias ExportError = MonitorMediaExporter.ExportError

        static func encode(
            sourceURL: URL, outputURL: URL, format: MonitorMediaExporter.Format,
            quality: MediaExportQuality, look: MonitorMediaExporter.Look?,
            progress: @escaping @Sendable (Double) -> Void
        ) async throws {
            let asset = AVURLAsset(
                url: sourceURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw ExportError.sessionSetupFailed
            }
            let picture = try await Picture(track: track)
            progress(0.05)
            try? FileManager.default.removeItem(at: outputURL)
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: format.avFileType)
            writer.metadata = try await MonitorMediaExporter.metadata(of: asset, replacing: look?.metadataReplacement)
            var lanes = [
                try videoLane(asset: asset, track: track, picture: picture, quality: quality, look: look, writer: writer)
            ]
            for audio in try await asset.loadTracks(withMediaType: .audio) {
                if let lane = try await audioLane(asset: asset, track: audio, format: format, writer: writer) {
                    lanes.append(lane)
                }
            }
            guard writer.startWriting() else { throw writer.error ?? ExportError.sessionSetupFailed }
            let duration = try await asset.load(.duration)
            do {
                writer.startSession(atSourceTime: .zero)
                for lane in lanes where !lane.reader.startReading() {
                    throw lane.reader.error ?? ExportError.sessionSetupFailed
                }
                try await pump(lanes, writer: writer, seconds: duration.seconds, progress: progress)
            } catch {
                lanes.forEach { $0.reader.cancelReading() }
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: outputURL)
                throw error
            }
            writer.endSession(atSourceTime: duration)
            await writer.finishWriting()
            guard writer.status == .completed else {
                try? FileManager.default.removeItem(at: outputURL)
                throw writer.error ?? ExportError.failed("export")
            }
            await MonitorMovieTimecode.copySourceTimecodeTrack(from: sourceURL, to: outputURL, as: format.avFileType)
            progress(0.95)
        }

        /// What the encoder has to keep from the camera's picture.
        private struct Picture {
            let width: Int
            let height: Int
            let transform: CGAffineTransform
            let framesPerSecond: Double
            let bitRate: Double
            let timeScale: CMTimeScale
            let tenBit: Bool
            let fullRange: Bool
            let color: [String: String]?

            init(track: AVAssetTrack) async throws {
                let (size, transform, rate, bits, scale, formats) = try await track.load(
                    .naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .naturalTimeScale,
                    .formatDescriptions)
                guard let format = formats.first else { throw ExportError.sessionSetupFailed }
                width = max(16, Int(abs(size.width).rounded()))
                height = max(16, Int(abs(size.height).rounded()))
                self.transform = transform
                framesPerSecond = Double(rate)
                bitRate = Double(bits)
                timeScale = scale
                tenBit = Self.bitsPerComponent(format) > 8
                func text(_ key: CFString) -> String? {
                    CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
                }
                fullRange =
                    (CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo)
                        as? Bool) == true
                if let primaries = text(kCMFormatDescriptionExtension_ColorPrimaries),
                    let transfer = text(kCMFormatDescriptionExtension_TransferFunction),
                    let matrix = text(kCMFormatDescriptionExtension_YCbCrMatrix)
                {
                    color = [
                        AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer,
                        AVVideoYCbCrMatrixKey: matrix,
                    ]
                } else {
                    color = nil
                }
            }

            /// The depth the format names, else the HEVC configuration record's own luma depth.
            private static func bitsPerComponent(_ format: CMFormatDescription) -> Int {
                if let bits = CMFormatDescriptionGetExtension(
                    format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int
                {
                    return bits
                }
                let atoms = CMFormatDescriptionGetExtension(
                    format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
                guard let record = (atoms as? [String: Any])?["hvcC"] as? Data, record.count > 17 else { return 8 }
                return Int(record[record.startIndex + 17] & 0x07) + 8
            }

            var pixelFormat: OSType {
                switch (tenBit, fullRange) {
                case (true, true): kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                case (true, false): kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                case (false, true): kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                case (false, false): kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                }
            }
        }

        /// One track on its way from the source to the export. Used by one task at a time.
        private final class Lane: @unchecked Sendable {
            let reader: AVAssetReader
            let output: AVAssetReaderOutput
            let input: AVAssetWriterInput
            let isVideo: Bool
            let append: (CMSampleBuffer) throws -> Bool
            init(
                reader: AVAssetReader, output: AVAssetReaderOutput, input: AVAssetWriterInput, isVideo: Bool,
                append: @escaping (CMSampleBuffer) throws -> Bool
            ) {
                self.reader = reader
                self.output = output
                self.input = input
                self.isVideo = isVideo
                self.append = append
            }
        }

        private static func videoLane(
            asset: AVAsset, track: AVAssetTrack, picture: Picture, quality: MediaExportQuality,
            look: MonitorMediaExporter.Look?, writer: AVAssetWriter
        ) throws -> Lane {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: picture.pixelFormat,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ])
            output.alwaysCopiesSampleData = false
            let raster = quality.rasterSize(width: picture.width, height: picture.height)
            var settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: raster.width,
                AVVideoHeightKey: raster.height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: max(
                        250_000,
                        Int(quality.videoBitRate(source: picture.bitRate, framesPerSecond: picture.framesPerSecond))),
                    AVVideoProfileLevelKey: (picture.tenBit
                        ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String,
                    AVVideoExpectedSourceFrameRateKey: max(1, Int(picture.framesPerSecond.rounded())),
                ] as [String: Any],
            ]
            if let color = picture.color { settings[AVVideoColorPropertiesKey] = color }
            guard reader.canAdd(output), writer.canApply(outputSettings: settings, forMediaType: .video) else {
                throw ExportError.sessionSetupFailed
            }
            reader.add(output)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            input.transform = picture.transform
            // The track's own clock: 23.976 and 59.94 fps are not whole steps of the default one.
            input.mediaTimeScale = picture.timeScale
            guard let look else {
                writer.add(input)
                return .init(reader: reader, output: output, input: input, isVideo: true) { input.append($0) }
            }
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: picture.pixelFormat,
                    kCVPixelBufferWidthKey as String: raster.width,
                    kCVPixelBufferHeightKey as String: raster.height,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                ])
            writer.add(input)
            let bake = try LookRenderer(look: look, size: CGSize(width: raster.width, height: raster.height))
            return .init(reader: reader, output: output, input: input, isVideo: true) { sample in
                guard let source = CMSampleBufferGetImageBuffer(sample), let pool = adaptor.pixelBufferPool else {
                    throw ExportError.failed("video")
                }
                return adaptor.append(
                    try bake.render(source, from: pool),
                    withPresentationTime: CMSampleBufferGetPresentationTimeStamp(sample))
            }
        }

        /// Applies the look in floating point and writes it back at the source's own bit depth.
        private struct LookRenderer {
            let look: MonitorMediaExporter.Look
            let size: CGSize
            let context: CIContext
            let filter: CIFilter

            init(look: MonitorMediaExporter.Look, size: CGSize) throws {
                self.look = look
                self.size = size
                context = MonitorMediaExporter.colorContext(preservingEncodedValues: look.preservingEncodedValues)
                filter = try MonitorMediaExporter.colorCubeFilter(look.cube)
            }

            func render(_ source: CVPixelBuffer, from pool: CVPixelBufferPool) throws -> CVPixelBuffer {
                var created: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &created)
                guard let target = created else { throw ExportError.failed("pixel buffer") }
                // The matrix and color tags the YCbCr conversion back has to use.
                CVBufferPropagateAttachments(source, target)
                let image = CIImage(cvPixelBuffer: source)
                filter.setValue(image.clampedToExtent(), forKey: kCIInputImageKey)
                let baked = (filter.outputImage ?? image).cropped(to: image.extent)
                let bounds = CGRect(origin: .zero, size: size)
                let fitted =
                    image.extent.size == size
                    ? baked
                    : baked.transformed(by: MonitorMediaExporter.transformFitting(image.extent, to: bounds))
                context.render(
                    fitted, to: target, bounds: bounds,
                    colorSpace: look.preservingEncodedValues
                        ? nil : image.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709))
                return target
            }
        }

        /// Audio is copied where the container holds it, so its quality never depends on the level.
        private static func audioLane(
            asset: AVAsset, track: AVAssetTrack, format: MonitorMediaExporter.Format, writer: AVAssetWriter
        ) async throws -> Lane? {
            guard let description = try await track.load(.formatDescriptions).first,
                let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
            else { return nil }
            let copies = format == .mov || stream.mFormatID == kAudioFormatMPEG4AAC
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track, outputSettings: copies ? nil : [AVFormatIDKey: kAudioFormatLinearPCM])
            output.alwaysCopiesSampleData = false
            let channels = min(2, max(1, Int(stream.mChannelsPerFrame)))
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: copies
                    ? nil
                    : [
                        AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: channels,
                        AVSampleRateKey: min(48_000, stream.mSampleRate > 0 ? stream.mSampleRate : 48_000),
                        AVEncoderBitRateKey: 128_000 * channels,
                    ], sourceFormatHint: description)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else { throw ExportError.sessionSetupFailed }
            reader.add(output)
            writer.add(input)
            return .init(reader: reader, output: output, input: input, isVideo: false) { input.append($0) }
        }

        private static func pump(
            _ lanes: [Lane], writer: AVAssetWriter, seconds: Double, progress: @escaping @Sendable (Double) -> Void
        ) async throws {
            nonisolated(unsafe) let writer = writer
            try await withThrowingTaskGroup(of: Void.self) { group in
                for lane in lanes {
                    group.addTask {
                        var reported = 0.0
                        while true {
                            try Task.checkCancellation()
                            guard writer.status == .writing else { throw writer.error ?? ExportError.failed("export") }
                            guard lane.input.isReadyForMoreMediaData else {
                                try await Task.sleep(for: .milliseconds(4))
                                continue
                            }
                            let more = try autoreleasepool { () -> Bool in
                                guard let sample = lane.output.copyNextSampleBuffer() else { return false }
                                guard CMSampleBufferGetNumSamples(sample) > 0 else { return true }
                                guard try lane.append(sample) else {
                                    throw writer.error ?? ExportError.failed(lane.isVideo ? "video" : "audio")
                                }
                                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                                // Half a percent at a time: a long clip has tens of thousands of frames.
                                if lane.isVideo, seconds > 0, time / seconds >= reported + 0.005 {
                                    reported = time / seconds
                                    progress(MonitorMediaExporter.mappedExportProgress(Float(reported)))
                                }
                                return true
                            }
                            if !more { break }
                        }
                        // A reader that stopped early would leave a shorter clip that looks finished.
                        guard lane.reader.status == .completed else {
                            throw lane.reader.error ?? ExportError.failed("this clip's media data is unreadable")
                        }
                        lane.input.markAsFinished()
                    }
                }
                try await group.waitForAll()
            }
        }
    }
#endif
