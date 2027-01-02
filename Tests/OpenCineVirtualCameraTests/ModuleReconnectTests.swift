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
            let server = Task.detached {
                ModuleReconnect.authenticate(module, secret: secret, as: .module)
            }
            let admitted = ModuleReconnect.authenticate(dock, secret: saved, as: .dock)
            #expect(admitted == matches)
            #expect(await server.value == matches)
            if matches {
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
