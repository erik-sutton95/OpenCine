import AppKit
import Foundation
import Observation
import OpenCineDesktopKit
import OpenCineVirtualCamera

/// One running camera module: its process and its private channel. The channel is a socket pair on
/// the child's standard input, so anything the module prints cannot corrupt it.
@MainActor @Observable
final class ModuleProcess: Identifiable {
    enum Phase: Equatable {
        case stopped
        case starting
        case running
        case crashed
    }

    nonisolated let id: String
    let module: InstalledModule
    let slot: VirtualCameraSlot
    private(set) var phase = Phase.stopped
    private(set) var status = ModuleStatus.idle
    private(set) var conflict: String?
    // Only a Process launched by this dock can ever receive a termination signal.
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var adopted: NSRunningApplication?
    @ObservationIgnored private var channel: FileHandle?
    @ObservationIgnored private var inbound = Data()
    @ObservationIgnored private var expectingExit = false
    @ObservationIgnored private var restartAfterExit = false
    /// Every message from the module, and `nil` once its process has ended. The dock's window
    /// coordinator decides what each one means for the windows.
    @ObservationIgnored var onEvent: (ModuleProcess, ModuleMessage?) -> Void = { _, _ in }
    /// When the process was last launched, so the dock can tell a slow start from a stuck one.
    @ObservationIgnored private(set) var startedAt: ContinuousClock.Instant?
    /// The module app's bundle identifier, for handing it keyboard focus.
    var bundleID: String? { Bundle(url: module.bundleURL)?.bundleIdentifier }

    init(module: InstalledModule, slot: VirtualCameraSlot) {
        id = module.manifest.id
        self.module = module
        self.slot = slot
    }

    func start() {
        guard phase != .running, phase != .starting else { return }
        conflict = nil
        guard let bundleID, let executable = Bundle(url: module.bundleURL)?.executableURL else {
            phase = .crashed
            status = .failed("The module's app bundle is damaged.")
            return
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { !$0.isTerminated }
        let saved = (try? Data(contentsOf: launchFile)).flatMap {
            try? JSONDecoder().decode(ModuleLaunch.self, from: $0)
        }
        switch ModuleLaunch.action(
            moduleID: id, slot: slot, running: running.map(\.processIdentifier), saved: saved)
        {
        case .launch:
            try? FileManager.default.removeItem(at: launchFile)
        case .reconnect(let launch):
            guard let app = running.first,
                app.executableURL?.resolvingSymlinksInPath() == executable.resolvingSymlinksInPath()
            else { refuseConflict(); return }
            reconnect(app, launch: launch)
            return
        case .conflict:
            refuseConflict()
            return
        }
        var sockets: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            phase = .crashed
            status = .failed("Could not open the module's channel.")
            return
        }
        // Writing to a module that has just gone must fail, not take the dock down with SIGPIPE.
        var noSignal: Int32 = 1
        setsockopt(
            sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let child = Process()
        child.executableURL = executable
        var environment = ProcessInfo.processInfo.environment
        environment["OPENCINE_DOCK_RECONNECT"] = "1"
        environment["OPENCINE_MODULE_ID"] = id
        environment["OPENCINE_MODULE_SLOT"] = String(slot.number)
        // The module hands the dock keyboard focus before the dock asks to quit.
        environment["OPENCINE_DOCK_BUNDLE_ID"] = Bundle.main.bundleIdentifier
        child.environment = environment
        child.standardInput = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        if let log = Self.logFile(for: id) {
            child.standardOutput = log
            child.standardError = log
        }
        child.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === finished else { return }
                self.exited(status: status)
            }
        }
        let handle = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
        do {
            try child.run()
            process = child
            attach(handle)
            phase = .starting
            startedAt = .now
            status = .idle
        } catch {
            phase = .crashed
            status = .failed(error.localizedDescription)
        }
    }

    private var launchFile: URL {
        DockModel.slotTableURL.deletingLastPathComponent()
            .appendingPathComponent("Launches", isDirectory: true)
            .appendingPathComponent("slot-\(slot.number).json")
    }

    private func remember(_ launch: ModuleLaunch) {
        guard let process, process.isRunning, launch.processID == process.processIdentifier,
            launch.moduleID == id, launch.slot == slot.number else { return }
        do {
            try FileManager.default.createDirectory(
                at: launchFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(launch).write(to: launchFile, options: .atomic)
        } catch {
            // Keep the live channel. A later dock will require operator intervention.
            NSLog("Could not save the camera module launch record.")
        }
    }

    private func refuseConflict() {
        let message = "\(module.manifest.displayName) is already open. Quit it when ready, then retry."
        conflict = message
        status = .failed(message)
        phase = .crashed
    }

    private func reconnect(_ app: NSRunningApplication, launch: ModuleLaunch) {
        phase = .starting
        startedAt = .now
        status = .connecting
        Task { [weak self] in
            let channel = await Task.detached { ModuleReconnect.connect(to: launch) }.value
            guard let self else { return }
            guard let channel, !app.isTerminated else {
                self.refuseConflict()
                self.onEvent(self, nil)
                return
            }
            self.adopted = app
            self.attach(channel)
        }
    }

    private func attach(_ handle: FileHandle) {
        channel = handle
        inbound = Data()
        expectingExit = false
        handle.readabilityHandler = { [weak self] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.channel === file else { return }
                if !data.isEmpty {
                    self.received(data)
                } else if self.adopted != nil {
                    // There is no Process termination handler on an adopted channel.
                    self.exited(status: 0)
                }
            }
        }
    }

    func send(_ message: DockMessage) {
        if case .quit = message { expectingExit = true }
        guard let channel, let data = try? LengthPrefixedJSON.encode(message) else { return }
        try? channel.write(contentsOf: data)
    }

    /// An adopted module can leave cooperatively only, after reporting its live state.
    func quit() {
        if adopted != nil {
            if phase == .running { send(.quit) }
            return
        }
        guard let process, process.isRunning else { return }
        send(.quit)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak process] in
            if process?.isRunning == true { process?.terminate() }
        }
    }

    var isProcessRunning: Bool { process?.isRunning == true || adopted?.isTerminated == false }

    func forceStop() {
        if process?.isRunning == true { process?.terminate() }
    }

    /// Stops a running module and starts it again once it has gone.
    func restartRunning() {
        guard process?.isRunning == true else { return }
        if case .live = status { return }
        restartAfterExit = true
        quit()
    }

    var activate: () -> Void {
        { [process, adopted] in
            if let adopted {
                if !adopted.isTerminated { adopted.activate() }
                return
            }
            guard let process, process.isRunning else { return }
            NSRunningApplication(processIdentifier: process.processIdentifier)?.activate()
        }
    }

    private func received(_ data: Data) {
        inbound.append(data)
        guard let messages: [ModuleMessage] = try? LengthPrefixedJSON.decodeAll(&inbound) else {
            inbound = Data()
            return
        }
        for message in messages {
            switch message {
            case .reconnect(let launch):
                remember(launch)
                continue
            case .ready(let moduleID):
                guard moduleID == id else { continue }
                phase = .running
            case .status(let next): status = next
            case .selectTab, .windowFrame, .shown, .closeRequested: break
            }
            onEvent(self, message)
        }
    }

    private func exited(status code: Int32) {
        if process != nil || adopted?.isTerminated == true {
            try? FileManager.default.removeItem(at: launchFile)
        }
        process = nil
        adopted = nil
        channel?.readabilityHandler = nil
        channel = nil
        if restartAfterExit {
            restartAfterExit = false
            phase = .stopped
            // Starting again first: the dock sees a module coming back, not a gap with no window.
            start()
            onEvent(self, nil)
        } else if expectingExit {
            phase = .stopped
            onEvent(self, nil)
        } else {
            phase = .crashed
            status = .failed("Stopped unexpectedly (\(code)). Its input shows a slate until restart.")
            onEvent(self, nil)
        }
    }

    private static func logFile(for id: String) -> FileHandle? {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/OpenCine", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(id).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }
}
