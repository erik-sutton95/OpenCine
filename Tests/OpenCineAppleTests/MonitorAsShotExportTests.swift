#if canImport(AVFoundation) && canImport(CoreImage) && !os(watchOS)
    import AVFoundation
    import CoreMedia
    import OpenCineApple
    import OpenCineMedia
    import VideoToolbox
    import XCTest

    /// A clip exported without a look keeps the camera's own picture and sound: the file itself
    /// under its own name, or the same streams in the container the operator picked. SIMULATED
    /// camera clips: real 10-bit HEVC with sound.
    final class MonitorAsShotExportTests: XCTestCase {
        private var root: URL!

        override func setUpWithError() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(
                "SIMULATED-as-shot-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("out"), withIntermediateDirectories: true)
        }
        override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

        /// The app presets MOV, and an MP4 clip keeps its own name: it was encoded again as 8-bit H.264.
        func testAClipUnderItsOwnNameIsTheCameraFileWhateverTheFormatPresetSays() async throws {
            for (name, type, preset) in [
                ("CLIP.MP4", AVFileType.mp4, MonitorMediaExporter.Format.mov), ("CLIP.MOV", .mov, .mp4),
                ("CLIP.MP4", .mp4, .mp4), ("CLIP.MOV", .mov, .mov),
            ] {
                let source = root.appendingPathComponent(name)
                try await Self.writeCameraMovie(to: source, as: type, sound: kAudioFormatMPEG4AAC)
                let result = try await MonitorReaderWriterMediaExporter.export(
                    sourceURL: source, outputURL: root.appendingPathComponent("out/" + name), format: preset,
                    metadata: ["filename": name]) { _ in }
                let before = try await Streams(of: source), after = try await Streams(of: result.videoURL)
                XCTAssertEqual(before.summary.prefix(11), "hvc1 10-bit")
                XCTAssertTrue(
                    try Data(contentsOf: result.videoURL) == Data(contentsOf: source),
                    "\(name) with \(preset.label) preset was \(before.summary), delivered \(after.summary)")
                XCTAssertNotNil(result.metadataURL, "The sidecar still travels with it")
                try FileManager.default.removeItem(at: result.videoURL)
                try FileManager.default.removeItem(at: source)
            }
        }

        func testAnotherContainerTakesTheClipsOwnStreamsOver() async throws {
            for (name, type, format, sound) in [
                ("CLIP.MP4", AVFileType.mp4, MonitorMediaExporter.Format.mov, kAudioFormatMPEG4AAC),
                ("CLIP.MOV", .mov, .mp4, kAudioFormatMPEG4AAC), ("CLIP.MOV", .mov, .mp4, kAudioFormatLinearPCM),
            ] {
                let source = root.appendingPathComponent(name)
                try await Self.writeCameraMovie(to: source, as: type, sound: sound)
                let result = try await MonitorReaderWriterMediaExporter.export(
                    sourceURL: source, outputURL: root.appendingPathComponent("out/CLIP." + format.rawValue),
                    format: format, metadata: String?.none) { _ in }
                let before = try await Streams(of: source), after = try await Streams(of: result.videoURL)
                XCTAssertTrue(
                    before.picture == after.picture && before.sound == after.sound,
                    "\(name) to \(format.label) was \(before.summary), delivered \(after.summary)")
                XCTAssertEqual(before.frameTimes, after.frameTimes)
                try FileManager.default.removeItem(at: result.videoURL)
                try FileManager.default.removeItem(at: source)
            }
        }

        /// MP4 does not hold ProRes: the clip leaves as its own file, never encoded.
        func testAClipTheContainerCannotHoldLeavesAsTheCameraFile() async throws {
            #if targetEnvironment(simulator)
                throw XCTSkip("The iOS simulator cannot make a ProRes clip")
            #endif
            let source = root.appendingPathComponent("CLIP.MOV")
            try await Self.writeCameraMovie(
                to: source, as: .mov, picture: .proRes422HQ, sound: kAudioFormatLinearPCM)
            let result = try await MonitorReaderWriterMediaExporter.export(
                sourceURL: source, outputURL: root.appendingPathComponent("out/CLIP.mp4"), format: .mp4,
                metadata: ["filename": "CLIP.MOV"]) { _ in }
            let before = try await Streams(of: source), after = try await Streams(of: result.videoURL)
            XCTAssertEqual(result.videoURL.lastPathComponent, "CLIP.MOV")
            XCTAssertTrue(
                try Data(contentsOf: result.videoURL) == Data(contentsOf: source),
                "CLIP.MOV in ProRes to MP4 was \(before.summary), delivered \(after.summary)")
            XCTAssertEqual(
                try Set(FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("out").path)),
                ["CLIP.MOV", "CLIP.meta.json"])
        }

        func testAnExportOntoTheClipItselfFailsAndLeavesTheClip() async throws {
            let source = root.appendingPathComponent("CLIP.MP4")
            try await Self.writeCameraMovie(to: source, as: .mp4, sound: kAudioFormatMPEG4AAC)
            let before = try Data(contentsOf: source)
            do {
                _ = try await MonitorReaderWriterMediaExporter.export(
                    sourceURL: source, outputURL: source, format: .mov, metadata: String?.none) { _ in }
                XCTFail("A clip cannot be its own export")
            } catch {}
            XCTAssertTrue(try Data(contentsOf: source) == before)
        }

        // MARK: - Reading back

        /// The encoded samples as stored, so a re-encode can never look the same.
        private struct Streams {
            var picture = Data(), sound = Data(), frameTimes: [Double] = [], summary = ""
            init(of url: URL) async throws {
                let asset = AVURLAsset(url: url)
                var formats: [String] = []
                for type in [AVMediaType.video, .audio] {
                    guard let track = try await asset.loadTracks(withMediaType: type).first else { continue }
                    let format = try await track.load(.formatDescriptions)[0]
                    let code = withUnsafeBytes(of: CMFormatDescriptionGetMediaSubType(format).bigEndian) {
                        String(decoding: $0, as: UTF8.self)
                    }
                    let depth = CMFormatDescriptionGetExtension(
                        format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int
                    formats.append(type == .video ? "\(code) \(depth ?? 8)-bit" : code)
                    let reader = try AVAssetReader(asset: asset)
                    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                    reader.add(output)
                    XCTAssertTrue(reader.startReading())
                    while let sample = output.copyNextSampleBuffer() {
                        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
                        if type == .video {
                            picture.append(try block.dataBytes())
                            frameTimes.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                        } else {
                            sound.append(try block.dataBytes())
                        }
                    }
                }
                let bytes = try FileManager.default.attributesOfItem(atPath: url.path)[.size] ?? 0
                summary = formats.joined(separator: " + ") + ", \(bytes) bytes"
            }
        }

        // MARK: - Synthesis

        private static func writeCameraMovie(
            to url: URL, as type: AVFileType, picture codec: AVVideoCodecType = .hevc, sound: AudioFormatID
        ) async throws {
            let writer = try AVAssetWriter(outputURL: url, fileType: type)
            var encoding: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: 640, AVVideoHeightKey: 360]
            if codec == .hevc {
                encoding[AVVideoCompressionPropertiesKey] = [
                    AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String
                ]
            }
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: encoding)
            let pixels = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: video,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                    kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360,
                ])
            var settings: [String: Any] = [
                AVFormatIDKey: sound, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            ]
            if sound == kAudioFormatLinearPCM {
                settings[AVLinearPCMBitDepthKey] = 24
                settings[AVLinearPCMIsFloatKey] = false
                settings[AVLinearPCMIsBigEndianKey] = false
                settings[AVLinearPCMIsNonInterleaved] = false
            }
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            writer.add(video)
            writer.add(audio)
            guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            writer.startSession(atSourceTime: .zero)
            for frame in 0..<12 {
                try await ready(video)
                let picture = try XCTUnwrap(picture(frame, from: pixels))
                XCTAssertTrue(pixels.append(picture, withPresentationTime: CMTime(value: Int64(frame), timescale: 25)))
                try await ready(audio)
                XCTAssertTrue(audio.append(try tone(frame)))
            }
            video.markAsFinished()
            audio.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }

        private static func ready(_ input: AVAssetWriterInput) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while !input.isReadyForMoreMediaData, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        /// A moving 10-bit ramp: 8 bits cannot carry its steps.
        private static func picture(
            _ frame: Int, from adaptor: AVAssetWriterInputPixelBufferAdaptor
        ) -> CVPixelBuffer? {
            var made: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made
            else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            for plane in 0..<2 {
                guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { return nil }
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                for row in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                    let line = (base + row * stride).assumingMemoryBound(to: UInt16.self)
                    for column in 0..<640 {
                        line[column] = UInt16(plane == 0 ? 64 + (column + row + frame * 9) % 876 : 512) << 6
                    }
                }
            }
            return buffer
        }

        private static func tone(_ frame: Int) throws -> CMSampleBuffer {
            let count = 1920
            let samples = (0..<count).map { Int16(8000 * sin(Double(frame * count + $0) * 0.0576)) }
            let format = try CMAudioFormatDescription(
                audioStreamBasicDescription: .init(
                    mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                    mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
                    mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0))
            let block = try CMBlockBuffer(length: count * 2)
            try samples.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
            return try CMSampleBuffer(
                dataBuffer: block, formatDescription: format, numSamples: count,
                presentationTimeStamp: CMTime(value: Int64(frame * count), timescale: 48_000), packetDescriptions: [])
        }
    }
#endif
