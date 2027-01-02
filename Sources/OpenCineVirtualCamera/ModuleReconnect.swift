#if os(macOS) || targetEnvironment(macCatalyst)
import CryptoKit
import Darwin
import Foundation
import OpenCineDesktopKit

/// The module keeps its loopback endpoint for its lifetime, accepting a new
/// controller only after EOF on the previous channel. No camera data goes here.
public final class ModuleReconnect: Sendable {
    private let listener: FileHandle
    let launch: ModuleLaunch

    init?(moduleID: String, slot: VirtualCameraSlot) {
        guard let socket = Self.socketHandle() else { return nil }
        var address = Self.loopback(port: 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket.fileDescriptor, $0, size) == 0
                    && listen(socket.fileDescriptor, 4) == 0
                    && getsockname(socket.fileDescriptor, $0, &size) == 0
            }
        }
        guard bound else { return nil }
        listener = socket
        launch = ModuleLaunch(
            moduleID: moduleID, slot: slot.number, processID: getpid(),
            port: UInt16(bigEndian: address.sin_port),
            secret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    /// Called by the module's blocking reader, never by the main actor.
    func acceptDock() -> FileHandle? {
        while true {
            let fd = accept(listener.fileDescriptor, nil, nil)
            if fd < 0, errno == EINTR { continue }
            guard fd >= 0 else { return nil }
            let channel = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            if Self.authenticate(channel, secret: launch.secret, as: .module) { return channel }
            try? channel.close()
        }
    }

    /// Called off the main actor by a replacement dock.
    public static func connect(to launch: ModuleLaunch) -> FileHandle? {
        guard let channel = socketHandle() else { return nil }
        var address = loopback(port: launch.port)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(channel.fileDescriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard connected, authenticate(channel, secret: launch.secret, as: .dock) else { return nil }
        return channel
    }

    private static func socketHandle() -> FileHandle? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static func loopback(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_port = port.bigEndian
        return address
    }

    enum Role: UInt8 { case dock, module }

    /// Both peers contribute a fresh challenge. Role-specific proofs prevent
    /// reflection, and a reused port never receives the persisted secret.
    static func authenticate(_ channel: FileHandle, secret: Data, as role: Role) -> Bool {
        guard secret.count == 32 else { return false }
        let fd = channel.fileDescriptor
        var enabled: Int32 = 1
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0,
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0
        else { return false }
        let key = SymmetricKey(data: secret)
        let local = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        func readBlock() -> Data? {
            var bytes = Data(count: 32)
            let count = bytes.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, MSG_WAITALL) }
            return count == bytes.count ? bytes : nil
        }
        do {
            try channel.write(contentsOf: local)
            guard let remote = readBlock() else { return false }
            let challenges = role == .dock ? local + remote : remote + local
            let peer: Role = role == .dock ? .module : .dock
            let proof = HMAC<SHA256>.authenticationCode(for: challenges + [role.rawValue], using: key)
            try channel.write(contentsOf: Data(proof))
            guard let response = readBlock(),
                HMAC<SHA256>.isValidAuthenticationCode(response, authenticating: challenges + [peer.rawValue], using: key)
            else { return false }
            timeout.tv_sec = 0
            return setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0
        } catch { return false }
    }
}
#endif
