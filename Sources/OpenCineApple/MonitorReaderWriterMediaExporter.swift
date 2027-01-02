#if canImport(AVFoundation) && canImport(CoreImage) && !os(watchOS)
    import AVFoundation
    import CoreImage
    import CoreMedia
    import CoreVideo
    import Foundation
    import OpenCineMedia
    import os

    /// Exports a complete movie with separate native video and audio readers.
    /// The app prepares its destination and sampled cube; this owner runs the native operation.
    public enum MonitorReaderWriterMediaExporter {
        public typealias Format = MonitorMediaExporter.Format
        public typealias ExportResult = MonitorMediaExporter.ExportResult
        public typealias ExportError = MonitorMediaExporter.ExportError

        public static func export<Metadata: Encodable & Sendable>(
            sourceURL: URL, outputURL: URL, format: Format, cube: CubeLUT? = nil,
            metadata: Metadata?, diagnostics: @escaping @Sendable (String) -> Void = { _ in },
            timecodeDiagnostics: (@Sendable (MonitorMovieTimecode.Diagnostic) -> Void)? = nil,
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> ExportResult {
            try await Operation(trace: diagnostics).export(
                sourceURL: sourceURL, outputURL: outputURL, format: format, cube: cube,
                metadata: metadata, timecodeDiagnostics: timecodeDiagnostics, progress: progress)
        }

        /// A recovered prefix cannot be passed to a delivery expecting ExportResult.
        public struct RecoveredPartial: Sendable {
            public let videoURL: URL
        }

        /// Explicit recovery only. The source must have an intact fast-start header
        /// and a demonstrably truncated media atom. No delivery sidecar is published.
        public static func recoverPartial(
            sourceURL: URL, outputURL: URL, format: Format, cube: CubeLUT? = nil,
            diagnostics: @escaping @Sendable (String) -> Void = { _ in },
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> RecoveredPartial {
            let inspection = MonitorMovieFile.inspect(sourceURL)
            guard inspection.hasHeader, inspection.mediaFraction != nil else {
                throw ExportError.failed("a partial movie with a readable header is required")
            }
            let staged = Operation.stagingURL(for: outputURL)
            defer { try? FileManager.default.removeItem(at: staged) }
            try await Operation(trace: diagnostics, recovering: true).transcode(
                sourceURL: sourceURL, outputURL: staged, format: format, cube: cube, progress: progress)
            try await MonitorMovieFile.validate(staged)
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: staged, to: outputURL)
            progress(1)
            return RecoveredPartial(videoURL: outputURL)
        }

        /// Builds a video/audio composition without source data tracks.
        public static func audioVisualExportAsset(
            from asset: AVAsset, diagnostics: @escaping @Sendable (String) -> Void = { _ in }
        ) async throws
            -> AVMutableComposition
        {
            try await Operation(trace: diagnostics).audioVisualExportAsset(from: asset)
        }

        private struct Operation: Sendable {
            let trace: @Sendable (String) -> Void
            var recovering = false

            static func stagingURL(for destination: URL) -> URL {
                destination.deletingLastPathComponent()
                    .appendingPathComponent(".\(UUID().uuidString)")
                    .appendingPathExtension(destination.pathExtension)
            }

            private var renderContext: CIContext {
                MonitorMediaExporter.colorContext(preservingEncodedValues: false)
            }
            private func describe(_ error: Error) -> String {
                let ns = error as NSError
                return "\(ns.domain) code=\(ns.code) \(ns.localizedDescription)"
            }

            func export<Metadata: Encodable & Sendable>(
                sourceURL: URL,
                outputURL: URL,
                format: Format,
                cube: CubeLUT?,
                metadata: Metadata?,
                timecodeDiagnostics: (@Sendable (MonitorMovieTimecode.Diagnostic) -> Void)?,
                progress: @escaping @Sendable (Double) -> Void
            ) async throws -> ExportResult {
                progress(0.02)
                trace(
                    "export start source=\(sourceURL.lastPathComponent) format=\(format.rawValue) bake=\(cube != nil) dest=\(outputURL.lastPathComponent)"
                )

                try Task.checkCancellation()
                let movie = Self.isMovie(sourceURL)
                if movie, !MonitorMovieFile.inspect(sourceURL).complete {
                    throw ExportError.failed("this clip's media data is incomplete")
                }
                // Validate before publishing anything at the requested destination.
                var destination = outputURL
                let staged = Self.stagingURL(for: destination)
                defer { try? FileManager.default.removeItem(at: staged) }
                let asShot = cube == nil && movie
                var copied = false
                if asShot,
                    canPassthroughCopy(sourceURL: sourceURL, outputURL: staged, format: format)
                {
                    trace("export path=passthrough-copy")
                    try FileManager.default.copyItem(at: sourceURL, to: staged)
                    copied = true
                    progress(0.9)
                } else if asShot {
                    trace("export path=rewrap")
                    if try await !rewrap(
                        sourceURL: sourceURL, outputURL: staged, format: format,
                        progress: progress)
                    {
                        trace("\(format.rawValue) cannot hold this clip; delivering the original")
                        destination = destination.deletingPathExtension()
                            .appendingPathExtension(sourceURL.pathExtension)
                        try FileManager.default.copyItem(at: sourceURL, to: staged)
                        copied = true
                    }
                    progress(0.95)
                } else {
                    trace("export path=reader-writer")
                    do {
                        try await transcode(
                            sourceURL: sourceURL, outputURL: staged, format: format, cube: cube,
                            progress: progress)
                    } catch {
                        trace("transcode failed \(describe(error))")
                        throw mappedExportError(error)
                    }
                }

                try await MonitorMovieFile.validate(staged, matching: sourceURL)
                if !copied {
                    await MonitorMovieTimecode.copySourceTimecodeTrack(
                        from: sourceURL, to: staged, as: format.avFileType,
                        diagnostics: { diagnostic in
                            if let timecodeDiagnostics {
                                timecodeDiagnostics(diagnostic)
                            } else {
                                trace(diagnostic.message)
                            }
                        })
                }
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: staged, to: destination)
                let metadataURL: URL?
                do {
                    metadataURL = try writeMetadataSidecar(metadata, nextTo: destination)
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    throw error
                }
                progress(1.0)
                trace("export done file=\(destination.lastPathComponent)")
                return ExportResult(videoURL: destination, metadataURL: metadataURL)
            }

            private static func isMovie(_ url: URL) -> Bool {
                MonitorMediaShareStaging.videoExtensions.contains(url.pathExtension.lowercased())
            }

            /// A destination that keeps the clip's own extension asks for the clip itself, whatever
            /// the format preset says.
            private func canPassthroughCopy(
                sourceURL: URL, outputURL: URL, format: Format
            ) -> Bool {
                let sourceExt = sourceURL.pathExtension.lowercased()
                let targetExt = format.rawValue
                return sourceExt == outputURL.pathExtension.lowercased() || sourceExt == targetExt
                    || (sourceExt == "m4v" && targetExt == "mp4")
            }

            /// The clip's own streams in another container. False, with nothing left behind, when
            /// that container cannot hold all of them (MP4 takes no ProRes).
            private func rewrap(
                sourceURL: URL, outputURL: URL, format: Format,
                progress: @escaping @Sendable (Double) -> Void
            ) async throws -> Bool {
                do {
                    let source = AVURLAsset(
                        url: sourceURL,
                        options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                    guard
                        let session = AVAssetExportSession(
                            asset: try await audioVisualExportAsset(from: source),
                            presetName: AVAssetExportPresetPassthrough)
                    else { return false }
                    session.metadata = try await source.load(.metadata)
                    try await run(session, to: outputURL, as: format.avFileType, progress: progress)
                    let made = AVURLAsset(url: outputURL)
                    for type in [AVMediaType.video, .audio] {
                        let kept = try await made.loadTracks(withMediaType: type).count
                        guard try await source.loadTracks(withMediaType: type).count == kept else {
                            throw ExportError.failed("a stream was left out")
                        }
                    }
                    return true
                } catch {
                    try? FileManager.default.removeItem(at: outputURL)
                    try Task.checkCancellation()
                    trace("rewrap failed \(describe(error))")
                    return false
                }
            }

            private func run(
                _ session: AVAssetExportSession, to url: URL, as type: AVFileType,
                progress: @escaping @Sendable (Double) -> Void
            ) async throws {
                nonisolated(unsafe) let session = session
                let ticks = Task {
                    while !Task.isCancelled {
                        progress(MonitorMediaExporter.mappedExportProgress(session.progress))
                        try? await Task.sleep(for: .milliseconds(180))
                    }
                }
                defer { ticks.cancel() }
                if #available(iOS 18, macOS 15, *) {
                    try await session.export(to: url, as: type)
                } else {
                    session.outputURL = url
                    session.outputFileType = type
                    try await withTaskCancellationHandler {
                        try await withCheckedThrowingContinuation {
                            (done: CheckedContinuation<Void, Error>) in
                            session.exportAsynchronously {
                                done.resume(
                                    with: session.status == .completed
                                        ? .success(())
                                        : .failure(session.error ?? ExportError.failed("export")))
                            }
                        }
                    } onCancel: {
                        session.cancelExport()
                    }
                }
            }

            /// Video+audio composition of `asset`, dropping `tmcd` and other data tracks.
            ///
            /// A source can carry a per-frame QuickTime timecode track. Feeding that original asset
            /// to `AVAssetExportSession` fails on iOS with `AVErrorInvalidSampleCursor` (−11880), which
            /// is why native Share and Save to Photos both died on the same export path.
            func audioVisualExportAsset(from asset: AVAsset) async throws -> AVMutableComposition {
                let composition = AVMutableComposition()
                let duration = try await asset.load(.duration)
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                let timecodeTracks = try await asset.loadTracks(withMediaType: .timecode)
                trace(
                    "source tracks video=\(videoTracks.count) audio=\(audioTracks.count) tmcd=\(timecodeTracks.count) duration=\(duration.seconds)"
                )
                guard !videoTracks.isEmpty else { throw ExportError.sessionSetupFailed }

                for track in videoTracks {
                    guard
                        let dest = composition.addMutableTrack(
                            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                    else { continue }
                    do {
                        try insert(
                            track, timeRange: try await track.load(.timeRange), into: dest,
                            fallbackDuration: duration)
                        dest.preferredTransform = try await track.load(.preferredTransform)
                    } catch {
                        trace(
                            "video insert failed: \(describe(error))")
                        composition.removeTrack(dest)
                    }
                }
                guard !(try await composition.loadTracks(withMediaType: .video)).isEmpty else {
                    throw ExportError.sessionSetupFailed
                }

                for track in audioTracks {
                    guard
                        let dest = composition.addMutableTrack(
                            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                    else { continue }
                    do {
                        try insert(
                            track, timeRange: try await track.load(.timeRange), into: dest,
                            fallbackDuration: duration)
                    } catch {
                        trace(
                            "audio insert failed: \(describe(error))")
                        composition.removeTrack(dest)
                    }
                }
                return composition
            }

            private func insert(
                _ source: AVAssetTrack,
                timeRange: CMTimeRange,
                into dest: AVMutableCompositionTrack,
                fallbackDuration: CMTime
            ) throws {
                do {
                    try dest.insertTimeRange(timeRange, of: source, at: .zero)
                } catch {
                    try dest.insertTimeRange(
                        CMTimeRange(start: .zero, duration: fallbackDuration), of: source, at: .zero
                    )
                }
            }

            func transcode(
                sourceURL: URL,
                outputURL: URL,
                format: Format,
                cube: CubeLUT?,
                progress: @escaping @Sendable (Double) -> Void
            ) async throws {
                progress(0.05)
                trace("reader/writer start")
                try await transcodeWithReaderWriter(
                    sourceURL: sourceURL, outputURL: outputURL, format: format, cube: cube,
                    progress: progress)
                trace("reader/writer completed")
                progress(0.95)
            }

            private func isInvalidSampleCursor(_ error: Error) -> Bool {
                let ns = error as NSError
                return ns.domain == AVFoundationErrorDomain
                    && ns.code == AVError.Code.invalidSampleCursor.rawValue
            }

            private func mappedExportError(_ error: Error) -> Error {
                if isInvalidSampleCursor(error) {
                    return ExportError.failed("this clip's media data is unreadable")
                }
                return error
            }

            /// Only a completed reader is EOF for an export. An explicit recovery
            /// may finish a prefix after a decode failure, never after cancellation.
            private func finished(_ reader: AVAssetReader) throws -> Bool {
                switch reader.status {
                case .completed: return true
                case .cancelled: throw CancellationError()
                case .failed:
                    guard recovering else { throw reader.error ?? ExportError.failed("media read failed") }
                    trace("partial recovery stopped at unreadable media")
                    return true
                default: return false
                }
            }

            /// A blocked read is an error even if a late sample arrives during cancellation.
            private static let sampleCopyQueue = DispatchQueue(
                label: "opencine.media-export.copy", attributes: .concurrent)

            private final class SampleCopyBox: Sendable {
                // Cancellation can outlast the second semaphore wait. Protect a late
                // copy publication and its concurrent read without changing either timeout.
                private let state = OSAllocatedUnfairLock<CMSampleBuffer?>(uncheckedState: nil)
                var sample: CMSampleBuffer? {
                    get { state.withLockUnchecked { $0 } }
                    set { state.withLockUnchecked { $0 = newValue } }
                }
            }

            private func copyNextSample(
                from output: AVAssetReaderTrackOutput,
                reader: AVAssetReader,
                timeout: TimeInterval = 8
            ) throws -> CMSampleBuffer? {
                let box = SampleCopyBox()
                let lock = DispatchSemaphore(value: 0)
                nonisolated(unsafe) let trackOutput = output
                Self.sampleCopyQueue.async {
                    box.sample = trackOutput.copyNextSampleBuffer()
                    lock.signal()
                }
                if lock.wait(timeout: .now() + timeout) == .timedOut {
                    reader.cancelReading()
                    _ = lock.wait(timeout: .now() + 1)
                    throw ExportError.failed("media read timed out")
                }
                return box.sample
            }

            private func transcodeWithReaderWriter(
                sourceURL: URL,
                outputURL: URL,
                format: Format,
                cube: CubeLUT?,
                progress: @escaping @Sendable (Double) -> Void
            ) async throws {
                let asset = AVURLAsset(
                    url: sourceURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first
                else {
                    throw ExportError.sessionSetupFailed
                }
                let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
                let naturalSize = try await videoTrack.load(.naturalSize)
                let transform = try await videoTrack.load(.preferredTransform)
                // Encode in the track's coded size and stamp `preferredTransform`. Using the
                // display size *and* the transform double-rotates sources that carry ±90°.
                let width = max(16, Int(abs(naturalSize.width).rounded()))
                let height = max(16, Int(abs(naturalSize.height).rounded()))
                let duration = try await asset.load(.duration)
                let progressDuration = MonitorMovieFile.scaledProgressDuration(
                    for: sourceURL, headerDuration: duration)
                trace(
                    "reader tracks coded=\(width)x\(height) duration=\(duration.seconds) progressDuration=\(progressDuration.seconds) audio=\(audioTrack != nil)"
                )

                let videoReader = try AVAssetReader(asset: asset)
                let videoOutput = AVAssetReaderTrackOutput(
                    track: videoTrack,
                    outputSettings: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ])
                videoOutput.alwaysCopiesSampleData = true
                guard videoReader.canAdd(videoOutput) else { throw ExportError.sessionSetupFailed }
                videoReader.add(videoOutput)

                var audioReader: AVAssetReader?
                var audioOutput: AVAssetReaderTrackOutput?
                if let audioTrack {
                    let reader = try AVAssetReader(asset: asset)
                    let output = AVAssetReaderTrackOutput(
                        track: audioTrack, outputSettings: audioPCMSettings())
                    output.alwaysCopiesSampleData = true
                    guard reader.canAdd(output) else { throw ExportError.sessionSetupFailed }
                    reader.add(output)
                    audioReader = reader
                    audioOutput = output
                }

                let writer = try AVAssetWriter(outputURL: outputURL, fileType: format.avFileType)
                let videoInput = AVAssetWriterInput(
                    mediaType: .video,
                    outputSettings: [
                        AVVideoCodecKey: AVVideoCodecType.h264,
                        AVVideoWidthKey: width,
                        AVVideoHeightKey: height,
                    ])
                videoInput.expectsMediaDataInRealTime = false
                videoInput.transform = transform
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                    assetWriterInput: videoInput,
                    sourcePixelBufferAttributes: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                        kCVPixelBufferWidthKey as String: width,
                        kCVPixelBufferHeightKey as String: height,
                    ])
                guard writer.canAdd(videoInput) else { throw ExportError.sessionSetupFailed }
                writer.add(videoInput)

                var audioInput: AVAssetWriterInput?
                if audioOutput != nil, let audioTrack {
                    let input = AVAssetWriterInput(
                        mediaType: .audio, outputSettings: await audioAACSettings(for: audioTrack))
                    input.expectsMediaDataInRealTime = false
                    guard writer.canAdd(input) else { throw ExportError.sessionSetupFailed }
                    writer.add(input)
                    audioInput = input
                }

                guard writer.startWriting() else {
                    throw writer.error ?? ExportError.sessionSetupFailed
                }
                let filter = cube.flatMap(colorCubeFilter(for:))
                let stats: ReaderWriterStats
                do {
                    guard videoReader.startReading() else {
                        throw mappedExportError(videoReader.error ?? ExportError.sessionSetupFailed)
                    }
                    if let audioReader, !audioReader.startReading() {
                        throw audioReader.error ?? ExportError.sessionSetupFailed
                    }
                    stats = try await appendReaderWriterSamples(
                        videoReader: videoReader,
                        videoOutput: videoOutput,
                        videoInput: videoInput,
                        adaptor: adaptor,
                        audioReader: audioReader,
                        audioOutput: audioOutput,
                        audioInput: audioInput,
                        writer: writer,
                        filter: filter,
                        duration: progressDuration,
                        progress: progress)
                    try Task.checkCancellation()
                } catch {
                    videoReader.cancelReading()
                    audioReader?.cancelReading()
                    if writer.status == .writing { writer.cancelWriting() }
                    throw error
                }

                progress(0.9)
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    writer.finishWriting { continuation.resume() }
                }
                try Task.checkCancellation()
                guard writer.status == .completed, stats.videoFrames > 0 else {
                    trace(
                        "writer failed status=\(writer.status.rawValue) video=\(stats.videoFrames) \(writer.error.map(describe) ?? "nil")"
                    )
                    try? FileManager.default.removeItem(at: outputURL)
                    throw writer.error
                        ?? mappedExportError(
                            videoReader.error ?? ExportError.failed("export"))
                }
                trace(
                    "writer finished frames=\(stats.videoFrames) audio=\(stats.audioSamples) lastPTS=\(stats.lastVideoPTS.seconds) recovery=\(recovering)"
                )
            }

            private func colorCubeFilter(for cube: CubeLUT) -> CIFilter? {
                let prepared = cube
                let cubeData = prepared.rgbaComponents.withUnsafeBytes { Data($0) }
                return CIFilter(
                    name: "CIColorCube",
                    parameters: [
                        "inputCubeDimension": prepared.size,
                        "inputCubeData": cubeData,
                    ])
            }

            private struct ReaderWriterStats {
                var videoFrames = 0
                var audioSamples = 0
                var lastVideoPTS = CMTime.zero
                var sessionStarted = false
            }

            private func audioPCMSettings() -> [String: Any] {
                [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ]
            }

            private func audioAACSettings(for track: AVAssetTrack) async -> [String: Any] {
                var sampleRate = 48_000.0
                var channels = 2
                if let format = try? await track.load(.formatDescriptions).first,
                    let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
                {
                    if asbd.mSampleRate > 0 { sampleRate = asbd.mSampleRate }
                    if asbd.mChannelsPerFrame > 0 { channels = Int(asbd.mChannelsPerFrame) }
                }
                return [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: channels,
                    AVEncoderBitRateKey: 192_000,
                ]
            }

            private func appendReaderWriterSamples(
                videoReader: AVAssetReader,
                videoOutput: AVAssetReaderTrackOutput,
                videoInput: AVAssetWriterInput,
                adaptor: AVAssetWriterInputPixelBufferAdaptor,
                audioReader: AVAssetReader?,
                audioOutput: AVAssetReaderTrackOutput?,
                audioInput: AVAssetWriterInput?,
                writer: AVAssetWriter,
                filter: CIFilter?,
                duration: CMTime,
                progress: @escaping @Sendable (Double) -> Void
            ) async throws -> ReaderWriterStats {
                var stats = ReaderWriterStats()
                var videoDone = false
                var audioDone = audioOutput == nil || audioInput == nil
                var idleSpins = 0
                while !videoDone || !audioDone {
                    try Task.checkCancellation()
                    guard writer.status == .writing else { throw writer.error ?? ExportError.failed("export") }
                    var progressed = false
                    if !videoDone {
                        if videoInput.isReadyForMoreMediaData,
                            let sample = try copyNextSample(from: videoOutput, reader: videoReader)
                        {
                            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                            startWriterSessionIfNeeded(writer, stats: &stats, at: pts)
                            try appendVideoSample(sample, adaptor: adaptor, filter: filter)
                            stats.videoFrames += 1
                            stats.lastVideoPTS = pts
                            if duration.seconds > 0, pts.seconds > 0 {
                                progress(min(0.9, 0.05 + 0.85 * pts.seconds / duration.seconds))
                            }
                            progressed = true
                        } else if try finished(videoReader) {
                            videoDone = true
                            videoInput.markAsFinished()
                            progressed = true
                        }
                    }
                    if !audioDone, let audioOutput, let audioInput, let audioReader {
                        if audioInput.isReadyForMoreMediaData,
                            let sample = try copyNextSample(from: audioOutput, reader: audioReader)
                        {
                            startWriterSessionIfNeeded(
                                writer, stats: &stats, at: CMSampleBufferGetPresentationTimeStamp(sample))
                            guard audioInput.append(sample) else {
                                throw writer.error ?? ExportError.failed("audio write failed")
                            }
                            stats.audioSamples += 1
                            progressed = true
                        } else if try finished(audioReader) {
                            audioDone = true
                            audioInput.markAsFinished()
                            progressed = true
                        }
                    }
                    if !progressed {
                        idleSpins += 1
                        guard idleSpins < 500 else { throw ExportError.failed("export stalled") }
                        try await Task.sleep(for: .milliseconds(10))
                    } else {
                        idleSpins = 0
                    }
                }
                if !recovering, audioReader != nil, stats.audioSamples == 0 {
                    throw ExportError.failed("this clip's audio is unreadable")
                }
                if stats.videoFrames == 0 {
                    // No decoded frame is a refusal whatever the reader reports: a cut-off
                    // sample (-11880) and undecodable data (-11821) both mean an unreadable clip.
                    trace("no decoded video \(videoReader.error.map(describe) ?? "nil")")
                    throw ExportError.failed("this clip's media data is unreadable")
                }
                return stats
            }

            private func startWriterSessionIfNeeded(
                _ writer: AVAssetWriter, stats: inout ReaderWriterStats, at time: CMTime
            ) {
                guard !stats.sessionStarted else { return }
                writer.startSession(atSourceTime: time)
                stats.sessionStarted = true
            }

            private func appendVideoSample(
                _ sample: CMSampleBuffer,
                adaptor: AVAssetWriterInputPixelBufferAdaptor,
                filter: CIFilter?
            ) throws {
                let timestamp = CMSampleBufferGetPresentationTimeStamp(sample)
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else {
                    throw ExportError.failed("video")
                }
                if let filter {
                    let source = CIImage(cvPixelBuffer: pixelBuffer)
                    filter.setValue(source.clampedToExtent(), forKey: kCIInputImageKey)
                    let output = (filter.outputImage ?? source).cropped(to: source.extent)
                    var rendered: CVPixelBuffer?
                    if let pool = adaptor.pixelBufferPool {
                        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &rendered)
                    }
                    if rendered == nil {
                        let width = CVPixelBufferGetWidth(pixelBuffer)
                        let height = CVPixelBufferGetHeight(pixelBuffer)
                        CVPixelBufferCreate(
                            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil,
                            &rendered)
                    }
                    guard let rendered else { throw ExportError.failed("pixel buffer") }
                    renderContext.render(output, to: rendered)
                    if !adaptor.append(rendered, withPresentationTime: timestamp) {
                        throw ExportError.failed("video")
                    }
                    return
                }
                if !adaptor.append(pixelBuffer, withPresentationTime: timestamp) {
                    throw ExportError.failed("video")
                }
            }

            private func writeMetadataSidecar<Metadata: Encodable & Sendable>(
                _ metadata: Metadata?, nextTo videoURL: URL
            ) throws -> URL? {
                guard let metadata else { return nil }
                let url = videoURL.deletingPathExtension().appendingPathExtension("meta.json")
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(metadata)
                try data.write(to: url, options: .atomic)
                return url
            }
        }
    }
#endif
