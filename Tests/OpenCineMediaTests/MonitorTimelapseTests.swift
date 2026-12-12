import Foundation
import OpenCineMedia
import Testing

struct MonitorTimelapseTests {
    @Test func settingsDefaultAndStayInRange() {
        let defaults = MonitorTimelapseSettings()
        #expect(!defaults.createAfterCapture)
        #expect(defaults.frameRate == 24 && defaults.longEdge == 1920 && defaults.bitrateMbps == 20)
        #expect(defaults.outputSize == .init(width: 1920, height: 1080))
        var settings = MonitorTimelapseSettings(frameRate: 500, longEdge: 2000, bitrateMbps: 0)
        #expect(settings.frameRate == 120 && settings.longEdge == 1920 && settings.bitrateMbps == 1)
        settings.frameRate = 0
        settings.longEdge = 4000
        settings.bitrateMbps = 900
        #expect(settings.frameRate == 1 && settings.longEdge == 3840 && settings.bitrateMbps == 200)
        #expect(settings.bitsPerSecond == 200_000_000)
    }

    @Test func aStoredCopyKeepsWhatItHoldsAndDefaultsTheRest() throws {
        let stored = Data(#"{"frameRate":30,"aspect":"9:16","codec":"HEVC","source":"future"}"#.utf8)
        let settings = try JSONDecoder().decode(MonitorTimelapseSettings.self, from: stored)
        #expect(settings.frameRate == 30 && settings.aspect == .portrait && settings.codec == .hevc)
        #expect(settings.source == .quickStitch && settings.longEdge == 1920)
        let round = try JSONDecoder().decode(
            MonitorTimelapseSettings.self, from: JSONEncoder().encode(settings))
        #expect(round == settings)
    }

    @Test func outputSizesAreEvenForEveryEdgeAndAspect() {
        #expect(MonitorTimelapseGeometry.outputSize(longEdge: 720, aspect: .landscape) == .init(width: 720, height: 406))
        #expect(MonitorTimelapseGeometry.outputSize(longEdge: 3840, aspect: .landscape) == .init(width: 3840, height: 2160))
        #expect(MonitorTimelapseGeometry.outputSize(longEdge: 1080, aspect: .portrait) == .init(width: 608, height: 1080))
        #expect(MonitorTimelapseGeometry.outputSize(longEdge: 1920, aspect: .square) == .init(width: 1920, height: 1920))
    }

    @Test func fitShowsTheWholeImageAndFillCoversTheFrame() {
        let source = MonitorTimelapseGeometry.Size(width: 6000, height: 4000)
        let output = MonitorTimelapseGeometry.Size(width: 1920, height: 1080)
        let fit = MonitorTimelapseGeometry.placement(source: source, output: output, framing: .fit)
        #expect(fit == .init(x: 150, y: 0, width: 1620, height: 1080))
        let fill = MonitorTimelapseGeometry.placement(source: source, output: output, framing: .fill)
        #expect(fill == .init(x: 0, y: -100, width: 1920, height: 1280))
        #expect(MonitorTimelapseGeometry.duration(frames: 48, frameRate: 24) == 2)
    }

    @Test func eachSourceTriesItsOwnFileFirstThenTheOthers() {
        let preview = URL(fileURLWithPath: "/p.jpg"), jpeg = URL(fileURLWithPath: "/j.jpg")
        let raw = URL(fileURLWithPath: "/r.nef")
        let frame = MonitorTimelapseFrame(preview: preview, jpeg: jpeg, raw: raw)
        #expect(MonitorTimelapseSource.quickStitch.candidates(frame) == [preview, jpeg, raw])
        #expect(MonitorTimelapseSource.originalJPEG.candidates(frame) == [jpeg, raw, preview])
        #expect(MonitorTimelapseSource.rawOriginals.candidates(frame) == [raw, jpeg, preview])
        #expect(MonitorTimelapseSource.rawOriginals.candidates(.init(preview: preview)) == [preview])
    }
}
