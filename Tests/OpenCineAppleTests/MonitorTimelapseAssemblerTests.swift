#if canImport(AVFoundation) && canImport(ImageIO) && canImport(CoreGraphics)
    import AVFoundation
    import CoreGraphics
    import Foundation
    import ImageIO
    import OpenCineApple
    import OpenCineMedia
    import Testing

    struct MonitorTimelapseAssemblerTests {
        @Test func assemblesEveryDecodableShotAtTheChosenRateAndSize() async throws {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("timelapse-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            var frames: [MonitorTimelapseFrame] = []
            for index in 0..<3 {
                let url = folder.appendingPathComponent("\(index).jpg")
                try Self.jpeg(width: 300 + index * 20, height: 200, grey: CGFloat(index) / 3).write(to: url)
                frames.append(.init(jpeg: url))
            }
            // A shot with no readable file is left out rather than failing the video.
            frames.insert(.init(jpeg: folder.appendingPathComponent("missing.jpg")), at: 1)
            let settings = MonitorTimelapseSettings(
                source: .originalJPEG, frameRate: 12, longEdge: 720, aspect: .square, framing: .fill,
                bitrateMbps: 2)
            let output = folder.appendingPathComponent("out.mov")
            let written = try await MonitorTimelapseAssembler.assemble(frames: frames, settings: settings, to: output)
            #expect(written == 3)
            let asset = AVURLAsset(url: output)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let size = try await track.load(.naturalSize)
            #expect(size == CGSize(width: 720, height: 720))
            let duration = try await asset.load(.duration).seconds
            #expect(abs(duration - 0.25) < 0.01)
        }

        @Test func aSequenceWithNoDecodableShotIsRefused() async throws {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("timelapse-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let output = folder.appendingPathComponent("out.mp4")
            await #expect(throws: MonitorTimelapseAssembler.Failure.noFrames) {
                try await MonitorTimelapseAssembler.assemble(
                    frames: [.init(preview: folder.appendingPathComponent("none.jpg"))],
                    settings: .init(), to: output)
            }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }

        private static func jpeg(width: Int, height: Int, grey: CGFloat) throws -> Data {
            let context = try #require(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(red: grey, green: grey, blue: grey, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let image = try #require(context.makeImage())
            let data = NSMutableData()
            let destination = try #require(
                CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            return data as Data
        }
    }
#endif
