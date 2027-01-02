#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import OpenCineDesktopKit
import Testing

@testable import OpenCineVirtualCamera

@Suite struct ModuleReconnectTests {
    @Test func onlyTheOriginalDockLaunchCanReattachAndReceiveLiveStatus() async throws {
        let secret = Data(repeating: 7, count: 32)
        for matches in [false, true] {
            var sockets = [Int32](repeating: 0, count: 2)
            try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
            let dock = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
            let module = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
            let saved = matches ? secret : Data(repeating: 8, count: 32)
            // Run blocking socket handshakes off the Swift cooperative pool so parallel tests
            // cannot delay peer scheduling past the 2-second SO_RCVTIMEO deadline.
            let results: (dock: Bool, module: Bool) = await withCheckedContinuation { continuation in
                let group = DispatchGroup()
                let lock = NSLock()
                var dockResult = false
                var moduleResult = false
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let ok = ModuleReconnect.authenticate(module, secret: secret, as: .module)
                    lock.lock()
                    moduleResult = ok
                    lock.unlock()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let ok = ModuleReconnect.authenticate(dock, secret: saved, as: .dock)
                    lock.lock()
                    dockResult = ok
                    lock.unlock()
                    group.leave()
                }
                group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                    lock.lock()
                    let pair = (dock: dockResult, module: moduleResult)
                    lock.unlock()
                    continuation.resume(returning: pair)
                }
            }
            #expect(results.dock == matches)
            #expect(results.module == matches)
            if matches && results.dock && results.module {
                let status = ModuleMessage.status(.live(cameraName: "SIMULATED"))
                let wire = try LengthPrefixedJSON.encode(status)
                try module.write(contentsOf: wire)
                var received = try #require(try dock.read(upToCount: wire.count))
                #expect(try LengthPrefixedJSON.decodeAll(&received) == [status])
            }
        }
    }
}
#endif
