#if canImport(AVFoundation) && !os(watchOS)
    import AVFoundation
    import Foundation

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

        /// Validate the audiovisual tracks independently. A full-length audio or
        /// timecode track can hide a shortened picture in the movie's duration.
        static func validate(_ url: URL, matching sourceURL: URL? = nil) async throws {
            let invalid = MonitorMediaExporter.ExportError.failed("export file is incomplete")
            guard inspect(url).complete else { throw invalid }
            let options = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
            let output = AVURLAsset(url: url, options: options)
            let source = sourceURL.map { AVURLAsset(url: $0, options: options) }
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
                    // Probe the last second of compressed samples without decoding the
                    // entire movie again. A readable header alone is insufficient.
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
                        try Task.checkCancellation()
                        guard sample.totalSampleSize > 0 else { continue }
                        let end = sample.outputPresentationTimeStamp + sample.outputDuration
                        if end.isNumeric { lastEnd = max(lastEnd ?? end, end) }
                    }
                    guard reader.status == .completed, let lastEnd,
                        (range.end - lastEnd).seconds <= 0.002
                    else { throw reader.error ?? invalid }
                }
            }
        }
    }
#endif
