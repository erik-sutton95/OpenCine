#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import OpenCineDesktopKit
import Testing

@Suite struct ModuleLaunchTests {
    @Test func aStandaloneOrAmbiguousInstanceBlocksLaunchWithoutGrantingOwnership() throws {
        let slot = try #require(VirtualCameraSlot(number: 1))
        let launch = ModuleLaunch(
            moduleID: "camera", slot: 1, processID: 42, port: 9000, secret: Data(repeating: 3, count: 32))
        let saved = try JSONDecoder().decode(ModuleLaunch.self, from: JSONEncoder().encode(launch))
        func action(_ pids: [Int32], _ record: ModuleLaunch?) -> ModuleLaunch.Action {
            ModuleLaunch.action(moduleID: "camera", slot: slot, running: pids, saved: record)
        }
        #expect(action([], saved) == .launch)
        #expect(action([42], nil) == .conflict)
        #expect(action([43], saved) == .conflict)
        #expect(action([42, 43], saved) == .conflict)
        #expect(action([42], saved) == .reconnect(launch))
        #expect(ModuleLaunch.action(moduleID: "other", slot: slot, running: [42], saved: saved) == .conflict)
        let otherSlot = try #require(VirtualCameraSlot(number: 2))
        #expect(ModuleLaunch.action(moduleID: "camera", slot: otherSlot, running: [42], saved: saved) == .conflict)
    }
}
#endif
