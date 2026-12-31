#if canImport(AVFoundation) && canImport(CoreImage) && !os(watchOS)
    import AVFoundation
    import CoreImage
    import Foundation
    import OpenCineMedia

    /// Full-raster native export, optional look baking and a JSON metadata sidecar.
    /// Storage locations and source-specific metadata values are supplied by the app.
    public enum MonitorMediaExporter {
        public enum Format: String, Sendable, CaseIterable, Identifiable {
            case mov
            case mp4
            public var id: String { rawValue }
            public var avFileType: AVFileType { self == .mov ? .mov : .mp4 }
            public var label: String { rawValue.uppercased() }
            /// The container a clip with this extension is already in.
            public static func matching(_ pathExtension: String) -> Format {
                ["mp4", "m4v"].contains(pathExtension.lowercased()) ? .mp4 : .mov
            }
        }

        /// A source adapter supplies the metadata key and output curve label.
        public struct MetadataReplacement: Sendable {
            public let key: String
            public let value: String
            public init(key: String, value: String) {
                self.key = key
                self.value = value
            }
        }

        /// Native baking takes a sampled look, without knowing how a camera encodes it.
        public struct Look: Sendable {
            public let cube: CubeLUT
            public let preservingEncodedValues: Bool
            public let metadataReplacement: MetadataReplacement?
            public init(
                cube: CubeLUT, preservingEncodedValues: Bool = false,
                metadataReplacement: MetadataReplacement? = nil
            ) {
                self.cube = cube
                self.preservingEncodedValues = preservingEncodedValues
                self.metadataReplacement = metadataReplacement
            }
        }

        private static let displayColorSpace =
            CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        private static let exportContext = CIContext(options: [
            .workingFormat: CIFormat.RGBAh,
            .workingColorSpace: displayColorSpace,
            .highQualityDownsample: true,
        ])
        private static let encodedLogContext = CIContext(options: [
            .workingFormat: CIFormat.RGBAf,
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .highQualityDownsample: true,
        ])

        public static func colorContext(preservingEncodedValues: Bool) -> CIContext {
            preservingEncodedValues ? encodedLogContext : exportContext
        }

        /// Export bake stays at the source raster. Preview LUT does not use this
        /// composition - it grades `AVPlayerItemVideoOutput` at `maxWorkingWidth`.
        /// Fitting a downscaled CI output into the composition buffer without this
        /// transform parks the picture in the bottom-left and fills the rest green.
        public static func transformFitting(_ source: CGRect, to target: CGRect)
            -> CGAffineTransform
        {
            guard source.width > 1, source.height > 1, target.width > 1, target.height > 1 else {
                return .identity
            }
            let scaleX = target.width / source.width
            let scaleY = target.height / source.height
            let scale = CGAffineTransform(scaleX: scaleX, y: scaleY)
            let scaledOrigin = CGPoint(x: source.minX, y: source.minY).applying(scale)
            return scale.concatenating(
                CGAffineTransform(
                    translationX: target.minX - scaledOrigin.x,
                    y: target.minY - scaledOrigin.y))
        }

        public enum ExportError: LocalizedError {
            case sessionSetupFailed
            case failed(String)
            /// The clip's own streams do not fit the chosen container. Encoding it again would
            /// cost quality the operator did not agree to, so the export stops and says so.
            case cannotRewrap(String)

            public var errorDescription: String? {
                switch self {
                case .sessionSetupFailed: "Couldn't create the export session for this clip."
                case .failed(let reason): "Export failed: \(reason)"
                case .cannotRewrap(let container):
                    "This clip cannot be kept as it is in a \(container) file. Set Format to Same as clip to share the original, or choose another quality."
                }
            }
        }

        public struct ExportResult: Sendable {
            public let videoURL: URL
            public let metadataURL: URL?
        }

        /// The session preset of a baked or untouched export before levels had their own encoder.
        /// This package no longer calls it; it stays while an app's pinned tests still do.
        public static func exportPreset(bakingLUT: Bool, compatible: [String]) -> String {
            if !bakingLUT { return AVAssetExportPresetPassthrough }
            let preferred = [
                AVAssetExportPresetHEVCHighestQuality, AVAssetExportPresetHEVC3840x2160,
                AVAssetExportPreset3840x2160, AVAssetExportPresetHEVC1920x1080,
                AVAssetExportPreset1920x1080, AVAssetExportPresetHighestQuality,
            ]
            return preferred.first { compatible.contains($0) } ?? AVAssetExportPresetHighestQuality
        }

        static func colorCubeFilter(_ cube: CubeLUT) throws -> CIFilter {
            let prepared = cube.colorCube
            guard
                let filter = CIFilter(
                    name: "CIColorCube",
                    parameters: [
                        "inputCubeDimension": prepared.size,
                        "inputCubeData": prepared.rgbaComponents.withUnsafeBytes { Data($0) },
                    ])
            else { throw ExportError.failed("look") }
            return filter
        }

        /// The caller prepares its destination URL before native work begins.
        /// Metadata is encoded after the video is readable, with the donor JSON policy.
        /// `original` without a look never encodes: the clip's own container (`format` nil, or the
        /// one it already has) is a byte copy, another one takes the clip's own streams over or
        /// fails. Everything else is encoded at its level.
        public static func export<Metadata: Encodable & Sendable>(
            sourceURL: URL, outputURL: URL, format: Format?, look: Look? = nil,
            quality: MediaExportQuality = .original, metadata: Metadata?,
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> ExportResult {
            let level = quality.encoding(changesPicture: look != nil)
            let source = Format.matching(sourceURL.pathExtension)
            if level != .original {
                try await MonitorMediaLevelEncoder.encode(
                    sourceURL: sourceURL, outputURL: outputURL, format: format ?? source, quality: level,
                    look: look, progress: progress)
            } else if format == nil || format == source {
                if FileManager.default.fileExists(atPath: outputURL.path) {
                    try FileManager.default.removeItem(at: outputURL)
                }
                try FileManager.default.copyItem(at: sourceURL, to: outputURL)
                progress(0.9)
            } else if let format {
                try await rewrap(sourceURL: sourceURL, outputURL: outputURL, format: format, progress: progress)
            }
            try await ensureFileReady(at: outputURL)
            let metadataURL = try writeMetadataSidecar(metadata, nextTo: outputURL)
            progress(1)
            return ExportResult(videoURL: outputURL, metadataURL: metadataURL)
        }

        /// Maps `AVAssetExportSession.progress` (0…1) onto the overlay's export band (5%…90%).
        public static func mappedExportProgress(_ sessionProgress: Float) -> Double {
            0.05 + Double(max(0, min(1, sessionProgress))) * 0.85
        }

        /// The movie's own metadata, with one value replaced when the picture's curve changed.
        static func metadata(of asset: AVAsset, replacing replacement: MetadataReplacement?) async throws
            -> [AVMetadataItem]
        {
            let source = try await asset.load(.metadata)
            guard let replacement else { return source }
            let item = AVMutableMetadataItem()
            item.keySpace = .quickTimeMetadata
            item.key = replacement.key as NSString
            item.value = replacement.value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return source.filter {
                $0.identifier?.rawValue != "mdta/\(replacement.key)"
                    && !($0.keySpace == .quickTimeMetadata && ($0.key as? String) == replacement.key)
            } + [item]
        }

        /// Moves the clip's own streams into another container without encoding them.
        private static func rewrap(
            sourceURL: URL, outputURL: URL, format: Format, progress: @escaping @Sendable (Double) -> Void
        ) async throws {
            guard
                let session = AVAssetExportSession(
                    asset: AVURLAsset(url: sourceURL), presetName: AVAssetExportPresetPassthrough)
            else { throw ExportError.cannotRewrap(format.label) }
            progress(0.05)
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            let reporter = ExportProgressReporter(session: session, report: progress)
            let progressTask = Task { await reporter.poll() }
            defer { progressTask.cancel() }
            do {
                try await run(session, to: outputURL, as: format.avFileType)
            } catch {
                try? FileManager.default.removeItem(at: outputURL)
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                throw ExportError.cannotRewrap(format.label)
            }
            progress(0.95)
        }

        private static func run(_ session: AVAssetExportSession, to outputURL: URL, as fileType: AVFileType)
            async throws
        {
            if #available(iOS 18, macOS 15, *) {
                try await session.export(to: outputURL, as: fileType)
                return
            }
            session.outputURL = outputURL
            session.outputFileType = fileType
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                nonisolated(unsafe) let exportSession = session
                exportSession.exportAsynchronously {
                    if exportSession.status == .completed {
                        cont.resume()
                    } else {
                        cont.resume(throwing: exportSession.error ?? ExportError.failed("export"))
                    }
                }
            }
        }

        /// Polls `AVAssetExportSession.progress` during transcode without crossing Swift 6 sendability.
        private final class ExportProgressReporter: @unchecked Sendable {
            private let session: AVAssetExportSession
            private let report: @Sendable (Double) -> Void

            init(session: AVAssetExportSession, report: @escaping @Sendable (Double) -> Void) {
                self.session = session
                self.report = report
            }

            func poll() async {
                while !Task.isCancelled {
                    let exportProgress = session.progress
                    if exportProgress > 0 {
                        report(MonitorMediaExporter.mappedExportProgress(exportProgress))
                    }
                    try? await Task.sleep(for: .milliseconds(180))
                }
            }
        }

        private static func ensureFileReady(at url: URL) async throws {
            for _ in 0..<20 {
                if FileManager.default.isReadableFile(atPath: url.path) { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                throw ExportError.failed("export file never became readable")
            }
        }

        private static func writeMetadataSidecar<Metadata: Encodable & Sendable>(
            _ metadata: Metadata?, nextTo videoURL: URL
        ) throws -> URL? {
            guard let metadata else { return nil }
            let url = videoURL.deletingPathExtension().appendingPathExtension("meta.json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(metadata).write(to: url, options: .atomic)
            return url
        }
    }
#endif
