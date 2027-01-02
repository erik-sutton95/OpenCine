#if canImport(AVFoundation) && !os(watchOS)
    import AVFoundation
    import CoreMedia
    import Foundation
    import OpenCineMedia

    /// Copies a source clip's QuickTime timecode (`tmcd`) track into a finished export.
    ///
    /// The track's format description and frame-number samples preserve its start value,
    /// frame quanta and drop-frame flags. Native transcoding does not reconstruct that data.
    public enum MonitorMovieTimecode {
        public struct Diagnostic: Sendable {
            public enum Level: Sendable {
                case information
                case error
            }

            public let level: Level
            public let message: String

            public init(level: Level, message: String) {
                self.level = level
                self.message = message
            }
        }

        /// Edits a private copy and replaces the finished export only after validation.
        /// Missing timecode or a failed replacement leaves the delivery unchanged.
        public static func copySourceTimecodeTrack(
            from sourceURL: URL, to outputURL: URL, as fileType: AVFileType,
            diagnostics: @escaping @Sendable (Diagnostic) -> Void = { _ in }
        ) async {
            await copySourceTimecodeTrack(
                from: sourceURL, to: outputURL, as: fileType, diagnostics: diagnostics, replace: nil)
        }

        static func copySourceTimecodeTrack(
            from sourceURL: URL, to outputURL: URL, as fileType: AVFileType,
            diagnostics: @escaping @Sendable (Diagnostic) -> Void,
            replace: (@Sendable (URL, URL) throws -> Void)?
        ) async {
            func report(_ level: Diagnostic.Level, _ message: String) {
                diagnostics(Diagnostic(level: level, message: message))
            }
            do {
                if MonitorMovieFile.mediaDataExtendsPastEndOfFile(at: sourceURL) {
                    report(.information, "timecode embed skipped: source mdat is truncated")
                    return
                }
                // Precise timing is required for cross-asset track inserts (AVFoundation -11838 / -11880).
                let source = try await MonitorMovieFile.openAsset(sourceURL, preciseTiming: true)
                guard let sourceTrack = try await source.loadTracks(withMediaType: .timecode).first
                else {
                    report(.information, "timecode embed skipped: source has no tmcd track")
                    return
                }
                let sourceRange = try await sourceTrack.load(.timeRange)
                let destination = try await MonitorMovieFile.openAsset(outputURL, preciseTiming: true)
                let destDuration = try await destination.load(.duration)
                let timeRange: CMTimeRange
                if destDuration.isNumeric, destDuration < sourceRange.duration {
                    timeRange = CMTimeRange(start: sourceRange.start, duration: destDuration)
                } else {
                    timeRange = sourceRange
                }

                let stage = StagedMediaFile(beside: outputURL)
                defer { stage.discard() }
                let stagedURL = stage.url
                try FileManager.default.copyItem(at: outputURL, to: stagedURL)

                let movie = try await MonitorMovieFile.openMutableMovie(stagedURL)
                movie.defaultMediaDataStorage = AVMediaDataStorage(url: stagedURL, options: nil)
                guard
                    let timecodeTrack = movie.addMutableTrack(
                        withMediaType: .timecode, copySettingsFrom: nil)
                else {
                    report(.error, "timecode embed: cannot add tmcd track to export")
                    return
                }
                try timecodeTrack.insertTimeRange(
                    timeRange, of: sourceTrack, at: .zero, copySampleData: true)
                if let video = try await movie.loadTracks(withMediaType: .video).first {
                    video.addTrackAssociation(to: timecodeTrack, type: .timecode)
                }
                try movie.writeHeader(
                    to: stagedURL, fileType: fileType, options: .addMovieHeaderToDestination)
                try await MonitorMovieFile.validate(stagedURL, matching: outputURL)
                let staged = try await MonitorMovieFile.openAsset(stagedURL)
                guard try await !staged.loadTracks(withMediaType: .timecode).isEmpty
                else {
                    report(.error, "timecode embed produced no timecode track")
                    return
                }
                try Task.checkCancellation()
                if let replace { try replace(stagedURL, outputURL) }
                else { try stage.commit(to: outputURL) }
                report(.information, "timecode embed succeeded")
            } catch {
                let ns = error as NSError
                report(
                    .error,
                    "timecode embed failed: \(ns.domain) code=\(ns.code) \(ns.localizedDescription)"
                )
            }
        }

    }
#endif
