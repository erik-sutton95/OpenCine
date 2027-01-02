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
            try Task.checkCancellation()
            let stage = StagedMediaFile(beside: outputURL)
            defer { stage.discard() }
            let level = quality.encoding(changesPicture: look != nil)
            let source = Format.matching(sourceURL.pathExtension)
            let copiedBytes: UInt64?
            if level == .original, format == nil || format == source {
                // An untouched camera original is an opaque byte copy, including
                // formats the native decoder cannot open.
                copiedBytes = try copyOriginal(from: sourceURL, to: stage)
                progress(0.9)
            } else {
                copiedBytes = nil
                let target = format ?? source
                if level == .original {
                    try await rewrap(sourceURL: sourceURL, outputURL: stage.url, format: target, progress: progress)
                } else {
                    try await MonitorMediaLevelEncoder.encode(
                        sourceURL: sourceURL, outputURL: stage.url, format: target, quality: level,
                        look: look, progress: progress)
                }
                try await MonitorMovieFile.validate(stage.url, matching: sourceURL)
            }
            let result = try publish(stage, to: outputURL, replacing: true, copiedBytes: copiedBytes, metadata: metadata)
            progress(1)
            return result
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
            let asset = try await MonitorMovieFile.openAsset(sourceURL)
            guard
                let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
            else { throw ExportError.cannotRewrap(format.label) }
            progress(0.05)
            do {
                try await run(session, to: outputURL, as: format.avFileType, progress: progress)
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                throw ExportError.cannotRewrap(format.label)
            }
            progress(0.95)
        }

        static func run(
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

        static func copyOriginal(from source: URL, to stage: StagedMediaFile) throws -> UInt64 {
            guard let size = StagedMediaFile.byteCount(at: source), size > 0 else {
                throw ExportError.failed("source file is missing or empty")
            }
            try FileManager.default.copyItem(at: source, to: stage.url)
            guard StagedMediaFile.byteCount(at: source) == size,
                StagedMediaFile.byteCount(at: stage.url) == size,
                FileManager.default.isReadableFile(atPath: stage.url.path) else {
                throw ExportError.failed("incomplete original copy")
            }
            return size
        }

        // Only serialize directory entry changes. Concurrent runs targeting the same
        // name must not roll back each other's metadata. The bulk writes stay outside.
        private static let publicationLock = NSLock()

        /// Both files are prepared before either is published. The movie name is the
        /// commit point. If promotion fails, put the previous sidecar back.
        static func publish<Metadata: Encodable & Sendable>(
            _ stage: StagedMediaFile, to destination: URL, replacing: Bool,
            copiedBytes: UInt64?, metadata: Metadata?
        ) throws -> ExportResult {
            try Task.checkCancellation()
            func commitMovie() throws {
                try stage.commit(to: destination, replacing: replacing, byteCount: copiedBytes)
            }
            guard let metadata else {
                try publicationLock.withLock { try commitMovie() }
                return ExportResult(videoURL: destination, metadataURL: nil)
            }
            let url = destination.deletingPathExtension().appendingPathExtension("meta.json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let bytes = try encoder.encode(metadata)
            let sidecar = StagedMediaFile(beside: url)
            defer { sidecar.discard() }
            try sidecar.write(bytes)

            try publicationLock.withLock {
                if !replacing, FileManager.default.fileExists(atPath: destination.path) {
                    throw CocoaError(.fileWriteFileExists)
                }
                var backup: StagedMediaFile?
                defer { backup?.discard() }
                if FileManager.default.fileExists(atPath: url.path) {
                    guard StagedMediaFile.byteCount(at: url) != nil else { throw CocoaError(.fileWriteFileExists) }
                    let previous = StagedMediaFile(beside: url)
                    try FileManager.default.linkItem(at: url, to: previous.url)
                    backup = previous
                }
                try sidecar.commit(to: url, replacing: backup != nil, byteCount: UInt64(bytes.count))
                do {
                    try commitMovie()
                } catch {
                    if let previous = backup {
                        // Retain the backup if the filesystem also refuses rollback.
                        backup = nil
                        guard rename(previous.url.path, url.path) == 0 else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                    } else if unlink(url.path) != 0, errno != ENOENT {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    throw error
                }
            }
            return ExportResult(videoURL: destination, metadataURL: url)
        }
    }
#endif
