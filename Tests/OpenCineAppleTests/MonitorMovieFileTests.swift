#if canImport(AVFoundation) && !os(watchOS)
    import AVFoundation
    import Foundation
    @testable import OpenCineApple
    import Testing
    import os

    @Suite struct MonitorMovieFileTests {
        private let header = Data([0, 0, 0, 8, 109, 111, 111, 118])

        @Test func completeAndUnknownPayloadsRemainDistinct() throws {
            try withFile(
                header + Data([0, 0, 0, 16, 109, 100, 97, 116]) + Data(repeating: 7, count: 8)
            ) { url in
                #expect(MonitorMovieFile.movieHasFinishedHeader(at: url))
                #expect(!MonitorMovieFile.mediaDataExtendsPastEndOfFile(at: url))
                #expect(MonitorMovieFile.mdatAvailableFraction(at: url) == nil)
            }
            try withFile(Data([0, 0, 0, 8, 102, 114, 101, 101])) { url in
                #expect(!MonitorMovieFile.movieHasFinishedHeader(at: url))
                #expect(!MonitorMovieFile.mediaDataExtendsPastEndOfFile(at: url))
                #expect(MonitorMovieFile.mdatAvailableFraction(at: url) == nil)
            }
        }

        @Test func unfinishedOrImpossibleMovieAtomsDoNotCountAsHeaders() throws {
            let media = Data([0, 0, 0, 8, 109, 100, 97, 116])
            let extended = Data([0, 0, 0, 1, 109, 111, 111, 118])
            for atom in [
                Data([0, 0, 0, 40, 109, 111, 111, 118]),
                Data([0, 0, 0, 7, 109, 111, 111, 118]),
                extended + Data([0, 0, 0, 0, 0, 0, 0, 8]),
                extended + Data(repeating: 255, count: 8),
                extended + Data(repeating: 0, count: 7),
            ] {
                try withFile(media + atom) { url in
                    #expect(!MonitorMovieFile.movieHasFinishedHeader(at: url))
                }
            }
        }

        @Test func ordinaryAndExtendedHeadersScaleOnlyTheMissingPayload() throws {
            let ordinary = Data([0, 0, 0, 40, 109, 100, 97, 116])
            let extended = Data([0, 0, 0, 1, 109, 100, 97, 116, 0, 0, 0, 0, 0, 0, 0, 48])
            for atom in [ordinary, extended] {
                try withFile(header + atom + Data(repeating: 7, count: 8)) { url in
                    #expect(MonitorMovieFile.movieHasFinishedHeader(at: url))
                    #expect(MonitorMovieFile.mediaDataExtendsPastEndOfFile(at: url))
                    #expect(MonitorMovieFile.mdatAvailableFraction(at: url) == 0.25)
                    let duration = CMTime(seconds: 10, preferredTimescale: 25_000)
                    #expect(
                        MonitorMovieFile.scaledProgressDuration(for: url, headerDuration: duration)
                            .seconds == 2.5)
                    #expect(
                        !MonitorMovieFile.scaledProgressDuration(for: url, headerDuration: .invalid)
                            .isValid)
                }
            }
        }

        @Test func incompletePassthroughNeverPublishesAMovieSidecarOrFinalProgress() async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let source = root.appendingPathComponent("source.mov")
            let destination = root.appendingPathComponent("delivery.mov")
            let media = Data([0, 0, 0, 8, 109, 100, 97, 116])
            for bytes in [
                media + Data([0, 0, 0, 32, 109, 111, 111, 118]),
                header + Data([0, 0, 0, 32, 109, 100, 97, 116]),
                header + media,
            ] {
                try bytes.write(to: source)
                await #expect(throws: (any Error).self) {
                    try await MonitorReaderWriterMediaExporter.export(
                        sourceURL: source, outputURL: destination, format: .mov, metadata: "clip"
                    ) { if $0 >= 1 { Issue.record("reported a finished delivery") } }
                }
                #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["source.mov"])
                #expect(try Data(contentsOf: source) == bytes)
            }
        }

        // SIMULATED two seconds of blue video, silent stereo AAC and 25 fps timecode.
        private var completeMovie: URL {
            URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/movie-timecode.mp4")
        }

        // Concurrent validations exercise compressed sample reads. Running this
        // test in a fresh process also exercises AVFoundation's first movie open.
        @Test func concurrentPassthroughExportsKeepEachMovieAndItsMetadata() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let source = completeMovie
            let original = try Data(contentsOf: source)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<20 {
                    group.addTask {
                        let destination = directory.appendingPathComponent("\(index).mp4")
                        let result = try await MonitorReaderWriterMediaExporter.export(
                            sourceURL: source, outputURL: destination, format: .mp4, metadata: index
                        ) { _ in }
                        #expect(result.videoURL == destination)
                        #expect(try Data(contentsOf: destination) == original)
                        let sidecar = try #require(result.metadataURL)
                        #expect(sidecar == directory.appendingPathComponent("\(index).meta.json"))
                        #expect(try JSONDecoder().decode(Int.self, from: Data(contentsOf: sidecar)) == index)
                    }
                }
                try await group.waitForAll()
            }
        }

        @Test func createOnlyExportCollisionPreservesTheExistingMovieAndSidecar() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let destination = directory.appendingPathComponent("delivery.mp4")
            let sidecar = directory.appendingPathComponent("delivery.meta.json")
            try Data([7]).write(to: destination)
            try Data([8]).write(to: sidecar)
            await #expect(throws: (any Error).self) {
                try await MonitorReaderWriterMediaExporter.export(
                    sourceURL: completeMovie, outputURL: destination, format: .mp4, metadata: "new"
                ) { if $0 == 1 { Issue.record("reported success after a collision") } }
            }
            #expect(try Data(contentsOf: destination) == Data([7]))
            #expect(try Data(contentsOf: sidecar) == Data([8]))
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
                == ["delivery.meta.json", "delivery.mp4"])
        }

        @Test func rewrapPublishesAReadableMovieAndSidecarTogether() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let destination = directory.appendingPathComponent("delivery.mov")
            let result = try await MonitorMediaExporter.export(
                sourceURL: completeMovie, outputURL: destination, format: .mov, metadata: "clip"
            ) { _ in }
            let movie = AVURLAsset(url: result.videoURL)
            #expect(try await movie.load(.duration).seconds == 2)
            for kind in [AVMediaType.video, .audio] {
                #expect(try await movie.loadTracks(withMediaType: kind).count == 1)
            }
            let sidecar = try #require(result.metadataURL)
            #expect(try JSONDecoder().decode(String.self, from: Data(contentsOf: sidecar)) == "clip")
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
                == ["delivery.meta.json", "delivery.mov"])
        }

        @Test func boundedAtomsDoNotProveTheFinalSamplesAreReadable() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let source = directory.appendingPathComponent("short.mp4")
            var bytes = try Data(contentsOf: completeMovie)
            let media = try #require(bytes.range(of: Data("mdat".utf8))).lowerBound - 4
            // Close the atom at EOF while leaving the last samples in the index.
            bytes.removeLast(180)
            let length = UInt32(bytes.count - media).bigEndian
            withUnsafeBytes(of: length) { bytes.replaceSubrange(media..<(media + 4), with: $0) }
            try bytes.write(to: source)
            #expect(MonitorMovieFile.movieHasFinishedHeader(at: source))
            #expect(!MonitorMovieFile.mediaDataExtendsPastEndOfFile(at: source))
            await #expect(throws: (any Error).self) {
                try await MonitorReaderWriterMediaExporter.export(
                    sourceURL: source, outputURL: directory.appendingPathComponent("delivery.mp4"),
                    format: .mp4, metadata: "clip"
                ) { if $0 == 1 { Issue.record("reported success despite unreadable samples") } }
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["short.mp4"])
        }

        @Test func failedTimecodeReplacementPreservesTheCompletedExport() async throws {
            let source = completeMovie
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let destination = directory.appendingPathComponent("delivery.mov")
            let result = try await MonitorReaderWriterMediaExporter.export(
                sourceURL: source, outputURL: destination, format: .mov, metadata: Optional<String>.none
            ) { _ in }
            #expect(result.videoURL == destination)
            let movie = AVURLAsset(url: destination)
            #expect(try await movie.load(.duration).seconds == 2)
            for kind in [AVMediaType.video, .audio, .timecode] {
                #expect(try await movie.loadTracks(withMediaType: kind).count == 1)
            }
            let original = try Data(contentsOf: destination)
            let attempted = OSAllocatedUnfairLock(initialState: false)
            await MonitorMovieTimecode.copySourceTimecodeTrack(
                from: source, to: destination, as: .mov, diagnostics: { _ in }
            ) { _, url in
                attempted.withLock { $0 = true }
                #expect(try Data(contentsOf: url) == original)
                throw CocoaError(.fileWriteOutOfSpace)
            }
            #expect(attempted.withLock { $0 })
            #expect(try Data(contentsOf: destination) == original)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["delivery.mov"])
        }

        @Test func timecodeAdmissionReportsTypedInformationWithoutTouchingOutput() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let source = directory.appendingPathComponent("partial.mov")
            let destination = directory.appendingPathComponent("export.mov")
            try (header + Data([0, 0, 0, 40, 109, 100, 97, 116])).write(to: source)
            let messages = OSAllocatedUnfairLock(initialState: [String]())
            await MonitorMovieTimecode.copySourceTimecodeTrack(
                from: source, to: destination, as: .mov
            ) { diagnostic in
                switch diagnostic.level {
                case .information:
                    messages.withLock { $0.append(diagnostic.message) }
                case .error:
                    Issue.record("partial source admission must report information")
                }
            }
            #expect(
                messages.withLock { $0 } == ["timecode embed skipped: source mdat is truncated"])
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }

        private func withFile(_ bytes: Data, check: (URL) throws -> Void) throws {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString)
            try bytes.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            try check(url)
        }
    }
#endif
