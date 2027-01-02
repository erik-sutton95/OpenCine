#if canImport(AVFoundation) && !os(watchOS)
    import AVFoundation
    import Foundation
    import os

    /// Inspects top-level movie atoms and the available payload of an incomplete movie.
    public enum MonitorMovieFile {
        /// A fast-start header can be intact even when the media following it is short.
        public static func movieHasFinishedHeader(at url: URL) -> Bool {
            inspect(url).hasHeader
        }

        public static func mediaDataExtendsPastEndOfFile(at url: URL) -> Bool {
            inspect(url).mediaFraction != nil
        }

        /// Available payload divided by declared payload for a truncated media atom.
        public static func mdatAvailableFraction(at url: URL) -> Double? {
            inspect(url).mediaFraction
        }

        /// Header duration scaled by how much of `mdat` is actually on disk.
        ///
        /// Sources can advertise a full clip duration while the file was cut off halfway
        /// through media data. Progress uses this so the bar isn't stuck at ~50% of a lying header.
        public static func scaledProgressDuration(for url: URL, headerDuration: CMTime) -> CMTime {
            guard headerDuration.isNumeric, headerDuration.seconds > 0,
                let fraction = mdatAvailableFraction(at: url), fraction > 0, fraction < 0.98
            else { return headerDuration }
            return CMTimeMultiplyByFloat64(headerDuration, multiplier: fraction)
        }

        struct Inspection {
            var hasHeader = false
            var mediaFraction: Double?
            var complete = false
        }

        /// Validate each entire atom, including the extended size field, before
        /// advancing. Subtract first so an untrusted 64-bit length cannot wrap.
        static func inspect(_ url: URL) -> Inspection {
            var result = Inspection()
            guard let file = try? FileHandle(forReadingFrom: url) else { return result }
            defer { try? file.close() }
            guard let size = try? file.seekToEnd() else { return result }
            var offset: UInt64 = 0
            while offset < size {
                let remaining = size - offset
                guard remaining >= 8, (try? file.seek(toOffset: offset)) != nil,
                    let bytes = try? file.read(upToCount: 8), bytes.count == 8
                else { return result }
                let type = String(decoding: bytes.suffix(4), as: UTF8.self)
                var length = bytes.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                var header: UInt64 = 8
                if length == 1 {
                    guard let extended = try? file.read(upToCount: 8), extended.count == 8
                    else { return result }
                    header = 16
                    length = extended.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                }
                guard length >= header else { return result }
                guard length <= remaining else {
                    if type == "mdat" {
                        result.mediaFraction = Double(remaining - header) / Double(length - header)
                    }
                    return result
                }
                if type == "moov" { result.hasHeader = true }
                offset += length
            }
            result.complete = result.hasHeader
            return result
        }

        // Opening movies, discovering audio codecs and reading compressed samples
        // can wait on dispatch work. Suspend the caller so they cannot occupy every
        // cooperative worker. Keep unrelated movies independent of a slow reader.
        private static let ioQueue = DispatchQueue(
            label: "opencine.media.movie-io", qos: .userInitiated, attributes: .concurrent)

        private static func performBlockingIO<Value>(
            _ operation: @escaping @Sendable () throws -> sending Value
        ) async throws -> sending Value {
            try Task.checkCancellation()
            let result: Value = try await withCheckedThrowingContinuation { continuation in
                ioQueue.async {
                    continuation.resume(with: Result { try operation() })
                }
            }
            try Task.checkCancellation()
            return result
        }

        static func openAsset(_ url: URL, preciseTiming: Bool = false) async throws -> AVURLAsset {
            try await performBlockingIO {
                let options = preciseTiming ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil
                return AVURLAsset(url: url, options: options)
            }
        }

        static func openMutableMovie(_ url: URL) async throws -> sending AVMutableMovie {
            try await performBlockingIO { AVMutableMovie(url: url, options: nil) }
        }

        // Both input creation and container compatibility checks consult audio
        // services. The caller awaits setup before using its writer again.
        static func addAudioInput(
            to writer: AVAssetWriter, settings: [String: any Sendable]?, sourceFormatHint: CMFormatDescription? = nil
        ) async throws -> AVAssetWriterInput {
            let input = try await performBlockingIO {
                AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: sourceFormatHint)
            }
            input.expectsMediaDataInRealTime = false
            nonisolated(unsafe) let setup = (writer: writer, input: input)
            try await performBlockingIO {
                guard setup.writer.canAdd(setup.input) else {
                    throw MonitorMediaExporter.ExportError.sessionSetupFailed
                }
                setup.writer.add(setup.input)
            }
            return input
        }

        private static let invalid = MonitorMediaExporter.ExportError.failed("export file is incomplete")

        /// Validate the audiovisual tracks independently. A full-length audio or
        /// timecode track can hide a shortened picture in the movie's duration.
        static func validate(_ url: URL, matching sourceURL: URL? = nil) async throws {
            guard inspect(url).complete else { throw invalid }
            let output = try await openAsset(url, preciseTiming: true)
            let source: AVURLAsset? = if let sourceURL {
                try await openAsset(sourceURL, preciseTiming: true)
            } else {
                nil
            }
            let duration = try await output.load(.duration)
            guard duration.isNumeric, duration > .zero, try await output.load(.isReadable) else { throw invalid }
            for type in [AVMediaType.video, .audio] {
                let tracks = try await output.loadTracks(withMediaType: type)
                if type == .video, tracks.isEmpty { throw invalid }
                let originals = try await source?.loadTracks(withMediaType: type)
                if let originals, originals.count != tracks.count { throw invalid }
                for (index, track) in tracks.enumerated() {
                    try Task.checkCancellation()
                    let range = try await track.load(.timeRange)
                    guard range.duration.isNumeric, range.duration > .zero else { throw invalid }
                    if let original = originals?[index] {
                        let expected = try await original.load(.timeRange).duration
                        // Allow container timescale rounding and one AAC packet of padding.
                        let tolerance = type == .audio ? 0.025 : 0.002
                        guard expected.isNumeric, expected > .zero,
                            abs(range.duration.seconds - expected.seconds) <= tolerance else { throw invalid }
                    }
                    try await validateEnd(of: track, in: output, range: range)
                }
            }
        }

        // Probe the last second of compressed samples without decoding the
        // entire movie again. A readable header alone is insufficient.
        private static func validateEnd(
            of track: AVAssetTrack, in output: AVURLAsset, range: CMTimeRange
        ) async throws {
            // This immutable track belongs to the local asset. Its caller awaits
            // the probe, and the reader and output never leave the I/O queue.
            nonisolated(unsafe) let track = track
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            try await withTaskCancellationHandler {
                try await performBlockingIO {
                    guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
                    let reader = try AVAssetReader(asset: output)
                    let samples = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                    guard reader.canAdd(samples) else { throw invalid }
                    reader.add(samples)
                    let start = max(range.start, range.end - CMTime(seconds: 1, preferredTimescale: 600))
                    reader.timeRange = CMTimeRange(start: start, end: range.end)
                    guard reader.startReading() else { throw reader.error ?? invalid }
                    // A reader can report completion at a short EOF. Ignore empty
                    // timing markers and use presentation times after edit lists
                    // and trim, taking the maximum for reordered video frames.
                    var lastEnd: CMTime?
                    while let sample = samples.copyNextSampleBuffer() {
                        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
                        guard sample.totalSampleSize > 0 else { continue }
                        let end = sample.outputPresentationTimeStamp + sample.outputDuration
                        if end.isNumeric { lastEnd = max(lastEnd ?? end, end) }
                    }
                    guard reader.status == .completed, let lastEnd,
                        (range.end - lastEnd).seconds <= 0.002
                    else { throw reader.error ?? invalid }
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
        }
    }
#endif
