#if canImport(AVFoundation) && canImport(CoreImage) && !os(watchOS)
    import AVFoundation
    import CoreVideo
    import Foundation
    import OpenCineMedia
    import Testing
    import VideoToolbox

    @testable import OpenCineApple

    /// Exports of generated clips, read back from the files they produced.
    @Suite(.serialized) struct MonitorMediaLevelExportTests {
        private struct Facts {
            var codec: FourCharCode = 0
            var bits = 0
            var width = 0
            var height = 0
            var frames = 0
            var framesPerSecond = 0.0
            var transfer: String?
            var audio: [AudioFormatID] = []
            var lumaLevels = 0
            var middleLuma = 0
        }

        private static var encodesProRes: Bool {
            #if targetEnvironment(simulator)
                false
            #else
                true
            #endif
        }

        private let folder: URL
        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("levels-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        private func finish() { try? FileManager.default.removeItem(at: folder) }

        private func export(
            _ source: URL, _ name: String, format: MonitorMediaExporter.Format = .mov,
            quality: MediaExportQuality, look: MonitorMediaExporter.Look? = nil
        ) async throws -> URL {
            try await MonitorMediaExporter.export(
                sourceURL: source, outputURL: folder.appendingPathComponent(name), format: format, look: look,
                quality: quality, metadata: String?.none, progress: { _ in }
            ).videoURL
        }

        @Test func aTenBitClipStaysTenBitAtEveryLevel() async throws {
            defer { finish() }
            let source = folder.appendingPathComponent("source.mov")
            try await writeClip(to: source, codec: .hevc, width: 2560, height: 1440)
            let original = try await facts(source)
            #expect(original.bits == 10 && original.frames == 12)
            for (quality, width, height) in [
                (MediaExportQuality.high, 2560, 1440), (.medium, 2560, 1440), (.low, 1920, 1080),
            ] {
                let made = try await facts(try await export(source, "\(quality.rawValue).mov", quality: quality))
                #expect(made.codec == kCMVideoCodecType_HEVC, "\(quality)")
                #expect(made.bits == 10, "\(quality)")
                #expect(made.width == width && made.height == height, "\(quality)")
                #expect(made.frames == original.frames, "\(quality)")
                #expect(abs(made.framesPerSecond - 24000.0 / 1001) < 0.01, "\(quality) \(made.framesPerSecond)")
                #expect(made.transfer == original.transfer, "\(quality)")
                #expect(made.audio == [kAudioFormatMPEG4AAC], "\(quality)")
                #expect(abs(made.middleLuma - original.middleLuma) <= 4, "\(quality)")
            }
        }

        @Test func aBakedLookKeepsMoreThanEightBitsOfTone() async throws {
            defer { finish() }
            let source = folder.appendingPathComponent("source.mov")
            try await writeClip(to: source, codec: .hevc, width: 1280, height: 720)
            let original = try await facts(source)
            for encodedValues in [true, false] {
                let made = try await facts(
                    try await export(
                        source, "baked-\(encodedValues).mov", quality: .original,
                        look: .init(cube: identityCube, preservingEncodedValues: encodedValues)))
                #expect(made.codec == kCMVideoCodecType_HEVC && made.bits == 10)
                #expect(made.lumaLevels > 300, "\(made.lumaLevels) luma levels from a 10-bit ramp")
                #expect(abs(made.middleLuma - original.middleLuma) <= 6)
            }
        }

        @Test func theOriginalInItsOwnContainerIsTheSameFile() async throws {
            defer { finish() }
            let source = folder.appendingPathComponent("source.MP4")
            try await writeClip(to: source, codec: .hevc, width: 640, height: 360, container: .mp4)
            let made = try await export(source, "copy.mp4", format: .mp4, quality: .original)
            #expect(try Data(contentsOf: made) == Data(contentsOf: source))
        }

        @Test func anotherContainerTakesTheClipsOwnStreams() async throws {
            defer { finish() }
            let source = folder.appendingPathComponent("source.mp4")
            try await writeClip(to: source, codec: .hevc, width: 640, height: 360, container: .mp4)
            let made = try await export(source, "moved.mov", quality: .original)
            #expect(try await videoSampleBytes(made) == videoSampleBytes(source))
        }

        /// ProRes does not belong in an MP4. This used to come back as a silent HEVC re-encode.
        @Test(.enabled(if: Self.encodesProRes, "The simulator has no ProRes encoder to make the clip with"))
        func aClipThatCannotBeRewrappedIsReportedNotEncodedAgain() async throws {
            defer { finish() }
            let source = folder.appendingPathComponent("source.mov")
            try await writeClip(to: source, codec: .proRes422, width: 640, height: 360, audio: false)
            let output = folder.appendingPathComponent("moved.mp4")
            do {
                _ = try await export(source, "moved.mp4", format: .mp4, quality: .original)
                Issue.record("A ProRes clip has no untouched MP4")
            } catch let error as MonitorMediaExporter.ExportError {
                guard case .cannotRewrap("MP4") = error else {
                    Issue.record("unexpected \(error)")
                    return
                }
            }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }

        @Test func aCutOffClipFailsInsteadOfComingBackShorter() async throws {
            defer { finish() }
            let whole = folder.appendingPathComponent("whole.mov")
            try await writeClip(to: whole, codec: .hevc, width: 1280, height: 720, audio: false)
            let source = folder.appendingPathComponent("cut.mov")
            var bytes = try Data(contentsOf: whole)
            // Blank the second half of the media data, keeping the index that promises it.
            let moov = try #require(bytes.range(of: Data("moov".utf8), options: .backwards)).lowerBound - 4
            bytes.replaceSubrange((moov / 2)..<moov, with: Data(count: moov - moov / 2))
            try bytes.write(to: source)
            await #expect(throws: (any Error).self) {
                _ = try await export(source, "cut-high.mov", quality: .high)
            }
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("cut-high.mov").path))
        }

        // MARK: Generated clips

        private var identityCube: CubeLUT {
            let size = 33
            var rgb: [Float] = []
            for blue in 0..<size {
                for green in 0..<size {
                    for red in 0..<size { rgb += [red, green, blue].map { Float($0) / Float(size - 1) } }
                }
            }
            return CubeLUT(size: size, rgb: rgb)
        }

        /// A moving 10-bit horizontal luma ramp at 23.976 fps, tagged Rec.709, with an AAC tone.
        private func writeClip(
            to url: URL, codec: AVVideoCodecType, width: Int, height: Int, container: AVFileType = .mov,
            audio: Bool = true
        ) async throws {
            let writer = try AVAssetWriter(outputURL: url, fileType: container)
            var settings: [String: Any] = [
                AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ]
            if codec == .hevc {
                settings[AVVideoCompressionPropertiesKey] = [
                    AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                    AVVideoAverageBitRateKey: 60_000_000,
                ]
            }
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            video.mediaTimeScale = 24000
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: video,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                ])
            writer.add(video)
            let sound: AVAssetWriterInput? = if audio {
                try await MonitorMovieFile.addAudioInput(
                    to: writer, settings: [
                        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                        AVEncoderBitRateKey: 192_000,
                    ])
            } else {
                nil
            }
            try #require(writer.startWriting())
            writer.startSession(atSourceTime: .zero)
            for frame in 0..<12 {
                try await ready(video, writer)
                try #require(
                    adaptor.append(
                        try ramp(width: width, height: height, shift: frame),
                        withPresentationTime: CMTime(value: CMTimeValue(frame * 1001), timescale: 24000)))
            }
            video.markAsFinished()
            if let sound {
                try await ready(sound, writer)
                try #require(sound.append(try tone(samples: 24_024)))
                sound.markAsFinished()
            }
            writer.endSession(atSourceTime: CMTime(value: 12 * 1001, timescale: 24000))
            await writer.finishWriting()
            try #require(writer.status == .completed, "\(String(describing: writer.error))")
        }

        private func ready(_ input: AVAssetWriterInput, _ writer: AVAssetWriter) async throws {
            while !input.isReadyForMoreMediaData {
                try #require(writer.status == .writing, "\(String(describing: writer.error))")
                try await Task.sleep(for: .milliseconds(2))
            }
        }

        private func ramp(width: Int, height: Int, shift: Int) throws -> CVPixelBuffer {
            var created: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, nil, &created)
            let buffer = try #require(created)
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            for plane in 0..<2 {
                let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                let rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
                for row in 0..<rows {
                    let line = (base + row * stride).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<width {
                        let code = plane == 0 ? 64 + (x * 876 / width + shift) % 876 : 512
                        line[x] = UInt16(code) << 6
                    }
                }
            }
            return buffer
        }

        private func tone(samples: Int) throws -> CMSampleBuffer {
            var stream = AudioStreamBasicDescription(
                mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 4,
                mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
            var format: CMAudioFormatDescription?
            CMAudioFormatDescriptionCreate(
                allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                extensions: nil, formatDescriptionOut: &format)
            var pcm = [Int16]()
            for index in 0..<samples {
                let value = Int16(8000 * sin(Double(index) * 2 * .pi * 440 / 48_000))
                pcm += [value, value]
            }
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: samples * 4, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: samples * 4, flags: 0, blockBufferOut: &block)
            let data = try #require(block)
            CMBlockBufferReplaceDataBytes(with: pcm, blockBuffer: data, offsetIntoDestination: 0, dataLength: samples * 4)
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: data, formatDescription: try #require(format), sampleCount: samples,
                presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
            return try #require(sample)
        }

        // MARK: Reading back

        private func facts(_ url: URL) async throws -> Facts {
            let asset = AVURLAsset(url: url)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let format = try #require(try await track.load(.formatDescriptions).first)
            var facts = Facts()
            facts.codec = CMFormatDescriptionGetMediaSubType(format)
            let atoms =
                CMFormatDescriptionGetExtension(
                    format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
                as? [String: Any]
            if let record = atoms?["hvcC"] as? Data { facts.bits = Int(record[record.startIndex + 17] & 7) + 8 }
            let size = try await track.load(.naturalSize)
            (facts.width, facts.height) = (Int(size.width), Int(size.height))
            facts.framesPerSecond = Double(try await track.load(.nominalFrameRate))
            facts.transfer =
                CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction)
                as? String
            for audio in try await asset.loadTracks(withMediaType: .audio) {
                for description in try await audio.load(.formatDescriptions) {
                    facts.audio.append(CMFormatDescriptionGetMediaSubType(description))
                }
            }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                ])
            reader.add(output)
            try #require(reader.startReading())
            while let sample = output.copyNextSampleBuffer() {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                if facts.frames == 0 {
                    CVPixelBufferLockBaseAddress(buffer, .readOnly)
                    let row = CVPixelBufferGetHeight(buffer) / 2
                    let line = (try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
                        + row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)).assumingMemoryBound(to: UInt16.self)
                    let codes = (0..<CVPixelBufferGetWidth(buffer)).map { Int(line[$0] >> 6) }
                    facts.lumaLevels = Set(codes).count
                    facts.middleLuma = codes[codes.count / 2]
                    CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
                }
                facts.frames += 1
            }
            return facts
        }

        private func videoSampleBytes(_ url: URL) async throws -> Data {
            let asset = AVURLAsset(url: url)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            try #require(reader.startReading())
            var bytes = Data()
            while let sample = output.copyNextSampleBuffer() {
                if let block = CMSampleBufferGetDataBuffer(sample) { bytes += try block.dataBytes() }
            }
            return bytes
        }
    }
#endif
