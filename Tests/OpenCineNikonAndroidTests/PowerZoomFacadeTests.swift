import Foundation
import Testing

@testable import OpenCineNikon
@testable import OpenCineNikonAndroid

/// SIMULATED ZR with a PZ lens over the Android facade: the hold drive, the lens flag, and the
/// Hi-Res Zoom switch on the Android wire.
struct PowerZoomFacadeTests {
    private func connect(to server: FakeZRServer) throws -> PTPIPClientSession {
        try PTPIPClientSession.connect(
            host: "127.0.0.1", port: server.port, timeoutMilliseconds: 2_000,
            strategy: .restoreProfileThenPairing, onPhase: { _, _ in })
    }

    @Test func holdAndReleaseDriveThePowerZoomAndARefusalThrows() throws {
        var options = FakeZRServer.Options()
        options.lensTypeML = 1 << 8
        let server = try FakeZRServer(options: options)
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        try session.powerZoom(.wide, speed: -2)
        try session.powerZoom(nil, speed: -2)
        #expect(server.receivedPowerZoomRequests() == [[1, 1, 3], [0, 1, 3]])

        let bootstrap = session.refreshAndroidPropertySnapshot(.bootstrap)
        #expect(bootstrap.properties.powerZoomLens == true)
        let wire = AndroidCameraPropertyReadbackWire.encode(bootstrap)
        #expect(wire.contains("powerZoomLens\ttrue"))
    }

    @Test func noPowerZoomLensRefusesTheDrive() throws {
        var options = FakeZRServer.Options()
        options.powerZoomResponseCode = PTPResponseCode.accessDenied.rawValue
        let server = try FakeZRServer(options: options)
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        #expect(throws: PTPIPClientSessionError.self) {
            try session.powerZoom(.tele, speed: 0)
        }
    }

    @Test func hiResZoomIsOfferedOnlyWhenTheBodyDescribesIt() throws {
        var options = FakeZRServer.Options()
        options.hiResZoom = 0
        let server = try FakeZRServer(options: options)
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        let bootstrap = session.refreshAndroidPropertySnapshot(.bootstrap)
        #expect(bootstrap.result == .accepted)
        #expect(bootstrap.controls.hiResZoom == ["Off", "On"])
        #expect(bootstrap.properties.hiResZoom == "Off")
        let wire = AndroidCameraPropertyReadbackWire.encode(bootstrap)
        #expect(wire.contains("hiResZoom\tOff"))

        let baseline = server.receivedPropertyWrites().count
        try session.applyAndroidControl(.hiResZoom, label: "On")
        #expect(
            Array(server.receivedPropertyWrites().dropFirst(baseline)) == [
                FakeZRPropertyWrite(
                    operation: .setDevicePropValueEx,
                    property: PTPPropertyCode.hiResZoom.rawValue, data: Data([1]))
            ])
    }

    @Test func aBodyWithoutHiResZoomHasNoSwitchAndStillRefreshes() throws {
        let server = try FakeZRServer()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        let bootstrap = session.refreshAndroidPropertySnapshot(.bootstrap)
        #expect(bootstrap.result == .accepted)
        #expect(bootstrap.controls.hiResZoom.isEmpty)
        #expect(bootstrap.properties.hiResZoom == nil)
        #expect(throws: PTPIPClientSessionError.self) {
            try session.applyAndroidControl(.hiResZoom, label: "On")
        }
    }
}
