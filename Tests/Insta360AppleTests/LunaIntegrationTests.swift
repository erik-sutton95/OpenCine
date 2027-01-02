import Foundation
@testable import Insta360Apple
@testable import Insta360AppleTestSupport
import Insta360Protocol
import OpenCineCore
import OpenCineCoreTestSupport
import Testing

/// The Luna `CameraIntegration` against a scripted backend (SHELL-02 step 4). Kotlin mirror:
/// `LunaIntegrationTest`, same method names; the sighting title and scan-failure tests are Swift
/// only (Android shows the advertised name and its app gates permissions and Bluetooth).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LunaIntegrationTests {
    let port = FakeLunaPort()
    let camera = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
    let when = Date(timeIntervalSince1970: 1_759_307_200)

    func integration() -> LunaIntegration { LunaIntegration(port: port, now: { [when] in when }) }

    func sighting() -> NearbyCamera {
        NearbyCamera(id: camera.uuidString, name: "Luna 1A2B", model: "Luna", routes: [.cameraAccessPoint])
    }

    @Test func discoveryListensPassivelyOverBluetooth() async throws {
        let luna = integration()
        #expect(luna.discoveryModes == [.passive])
        var active = 0
        for await _ in luna.discover(.active) { active += 1 }
        #expect(active == 0)

        let lists = luna.discover(.passive)
        var iterator = lists.makeAsyncIterator()
        #expect(await iterator.next() == [])
        port.emit(.discovered(MonitorCamera(id: camera, name: "Luna 1A2B", model: LunaProtocol.model, capabilities: [])))
        #expect(await iterator.next() == [sighting()])
        try await port.waitForActivity { port.scans == 1 }
        #expect(port.scans == 1 && port.connects.isEmpty, "listening never connects")

        let consumer = Task { for await _ in lists {} }
        consumer.cancel()
        await consumer.value
        try await port.waitForActivity { port.scanStops == 1 }
    }

    /// A Luna advertises its serial's end and no model, so a sighting reads "Luna", never a body
    /// it may not be (a Luna Pro is no Luna Ultra).
    @Test func sightingsNameTheCameraAfterItsFamily() async {
        #expect(LunaIntegration.title(advertised: " 1A2B3C ") == "Luna 1A2B3C")
        #expect(LunaIntegration.title(advertised: "Luna Ultra 1A2B") == "Luna Ultra 1A2B")
        #expect(LunaIntegration.title(advertised: "Luna Pro 1A2B") == "Luna Pro 1A2B")
        #expect(LunaIntegration.title(advertised: "") == "Luna")
        let luna = integration()
        var iterator = luna.discover(.passive).makeAsyncIterator()
        _ = await iterator.next()
        port.emit(.discovered(MonitorCamera(id: camera, name: "1A2B", model: LunaModel.familyReportedName, capabilities: [])))
        let sightings = await iterator.next()
        #expect(sightings?.map(\.name) == ["Luna 1A2B"] && sightings?.map(\.model) == ["Luna"])
    }

    /// Each supported body has its own profile; the saved camera is named after the body the
    /// connection identified, not the sighting's family name. Kotlin mirror, same name.
    @Test func aConnectedCameraIsSavedAsTheBodyItReported() async throws {
        let luna = integration()
        #expect(luna.profiles.map(\.title) == ["Luna Ultra", "Luna Pro"])
        #expect(luna.profiles.map(\.id) == ["\(luna.id.rawValue).luna-ultra", "\(luna.id.rawValue).luna-pro"])
        for model in LunaModel.supported {
            port.connectedModel = model
            let events = luna.connect(.nearby(sighting()))
            try await port.waitForActivity { port.connects.count == LunaModel.supported.firstIndex(of: model)! + 1 }
            port.finishConnect()
            var saved: SavedCamera?
            for await case .connected(let camera) in events { saved = camera.saved }
            #expect(saved?.model == model.name)
        }
        port.connectedModel = nil
        let events = luna.connect(.nearby(sighting()))
        try await port.waitForActivity { port.connects.count == 3 }
        port.finishConnect()
        var saved: SavedCamera?
        for await case .connected(let camera) in events { saved = camera.saved }
        #expect(saved?.model == "Luna", "a port that cannot identify the body keeps the family name")
    }

    @Test func aScanThatCannotStartIsReportedAndRetried() async throws {
        let luna = integration()
        var reported: [ConnectionFailure?] = []
        let failed = LunaTestSignal(), recovered = LunaTestSignal()
        luna.onDiscoveryFailure = { failure in
            reported.append(failure)
            if failure == nil { recovered.signal() } else { failed.signal() }
        }
        let off = ConnectionFailure.luna(.radioOff(.bluetooth), "bluetooth.off", "off", actions: [.openSettings, .retry])
        port.scanFailure = off
        let lists = luna.discover(.passive)
        var iterator = lists.makeAsyncIterator()
        #expect(await iterator.next() == [])
        try await failed.wait()
        #expect(luna.discoveryFailure == off)
        port.scanFailure = nil
        luna.retryDiscovery()
        try await recovered.wait()
        #expect(luna.discoveryFailure == nil)
        #expect(port.scans == 2 && reported == [off, nil])
        port.emit(.discovered(MonitorCamera(id: camera, name: "Luna 1A2B", model: LunaProtocol.model, capabilities: [])))
        #expect(await iterator.next() == [sighting()], "discovery stayed subscribed")
    }

    @Test func phasesMapToProgressAndPrompts() async throws {
        let luna = integration()
        let events = luna.connect(.nearby(sighting()))
        port.emit(.phase(.connecting))
        port.emit(.phase(.awaitingApproval))
        port.joinedNetwork = "LUNA-1A2B"
        port.emit(.phase(.readingWiFi))
        port.emit(.note("If this takes long, open Settings › Wi-Fi and join “LUNA-1A2B”."))
        port.emit(.phase(.openingVideo))
        port.emit(.phase(.streaming))
        port.connectedSerial = "SN-LUNA"
        try await port.waitForActivity { port.connects.count == 1 }
        port.finishConnect()

        var seen: [String] = []
        var connected: ConnectedCamera?
        for await event in events {
            switch event {
            case .progress(let progress, let prompt):
                #expect(progress.steps == LunaIntegration.steps)
                seen.append("\(progress.phase) \(progress.current) \(prompt.map(describe) ?? "-") \(progress.note ?? "-")")
            case .connected(let camera): connected = camera
            case .failed(let failure): Issue.record("failed: \(failure.code)")
            }
        }
        #expect(
            seen == [
                // The Wi-Fi step reads its phase; a backend note never replaces it (main's caption).
                "link 0 - -", "negotiating 0 - -", "awaitingApproval 0 approve: Approve on the camera -",
                "joiningNetwork 1 - Reading Wi-Fi credentials…", "link 2 - -", "link 3 - -",
            ])
        let saved = try #require(connected?.saved)
        #expect(saved.id == camera.uuidString && saved.integration == luna.id)
        #expect(saved.device == .durable("SN-LUNA", integration: luna.id) && saved.lastConnected == when)
        #expect(saved.routes.map(\.kind) == [.cameraAccessPoint] && saved.routes[0].network == "LUNA-1A2B")
        #expect(saved.routes[0].bluetooth && saved.preferredRoute == saved.routes[0].id)
        #expect(connected?.session is LunaCameraSession)
    }

    /// II-202: the baseline scanned for a few seconds and connected over Bluetooth when the camera
    /// advertised; only then did it dial saved Wi-Fi. The shared model dialled saved Wi-Fi at once.
    @Test func aSavedReconnectWaitsForTheBluetoothAdvertBeforeSavedWiFi() async throws {
        let port = FakeLunaPort()
        let entered = LunaTestSignal(), gate = FakeGate()
        let luna = LunaIntegration(port: port, now: { [when] in when }, sleep: { _ in
            entered.signal()
            await gate.wait()
        })
        port.savedWiFi.insert(camera)
        let ap = SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-1A2B", bluetooth: true)
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, advertisedName: "Luna 1A2B",
            model: LunaProtocol.model, routes: [ap], preferredRoute: ap.id)
        let events = luna.connect(.saved(saved, route: ap.id))
        let looking = LunaTestSignal()
        var seen: [(phase: ConnectionPhase, note: String?)] = []
        let consumer = Task {
            for await case .progress(let progress, _) in events {
                seen.append((progress.phase, progress.note))
                if progress.note == "Looking for the camera" { looking.signal() }
            }
        }
        // The grace is running: no Wi-Fi dial yet, and the card says it is looking.
        try await entered.wait()
        #expect(port.connects.isEmpty, "the saved Wi-Fi path must wait for the advert")
        try await looking.wait()
        // The camera now advertises: Bluetooth is the route the backend takes.
        port.seen.insert(camera)
        port.emit(.discovered(MonitorCamera(
            id: camera, name: "Luna 1A2B", model: LunaProtocol.model, capabilities: [])))
        gate.open()
        try await port.waitForActivity { port.connects.count == 1 }
        port.finishConnect()
        await consumer.value
        #expect(port.connectSawSighting == true, "the advert chose the Bluetooth bootstrap")
        #expect(!seen.contains { $0.phase == .joiningNetwork }, "saved Wi-Fi is not dialled before the advert")
    }

    @Test func theSightingGraceKeepsTheScanWhenTheLastListenerLeaves() async throws {
        let port = FakeLunaPort()
        let entered = LunaTestSignal(), gate = FakeGate()
        let luna = LunaIntegration(port: port, now: { [when] in when }, sleep: { _ in
            entered.signal()
            await gate.wait()
        })
        port.savedWiFi.insert(camera)
        let listening = Task { for await _ in luna.discover(.passive) {} }
        try await port.waitForActivity { port.scans == 1 }
        let ap = SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-1A2B", bluetooth: true)
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, advertisedName: "Luna 1A2B",
            model: LunaProtocol.model, routes: [ap], preferredRoute: ap.id)
        let consumer = Task { for await _ in luna.connect(.saved(saved, route: ap.id)) {} }
        try await entered.wait()
        listening.cancel()
        await listening.value
        #expect(port.scanStops == 0, "the grace still needs the scan after the last listener leaves")
        port.seen.insert(camera)
        gate.open()
        try await port.waitForActivity { port.connects.count == 1 }
        port.finishConnect()
        await consumer.value
    }

    @Test func legacyCredentialsRequireBluetoothBeforeTheShortcutCanBeUsed() throws {
        let legacy = Data(#"{"ssid":"LUNA-A","password":"synthetic1"}"#.utf8)
        var wifi = try JSONDecoder().decode(LunaStoredWiFi.self, from: legacy)
        #expect(wifi.verifiedSerial == nil)
        wifi.serial = "SN-A"
        let saved = try JSONEncoder().encode(wifi)
        #expect(try JSONDecoder().decode(LunaStoredWiFi.self, from: saved).verifiedSerial == "SN-A")
    }

    @Test(arguments: ["SN-B", nil] as [String?])
    func aDifferentApprovedCameraCannotReplaceASavedIdentity(serial: String?) async throws {
        let luna = integration()
        let ap = SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-A", bluetooth: true)
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, device: .durable("SN-A", integration: luna.id),
            advertisedName: "Luna A", model: LunaProtocol.model, routes: [ap])
        port.connectedSerial = serial
        port.onConnect = { [weak port] in port?.finishConnect() }
        let events = luna.connect(.saved(saved, route: ap.id))
        var refused = false
        for await event in events {
            switch event {
            case .connected: Issue.record("The other camera was published")
            case .failed(let failure): refused = failure.reason == .wrongCamera
            default: break
            }
        }
        #expect(refused)
        #expect(port.forgotten.isEmpty)
    }

    @Test func aSavedCameraKeepsItsRecord() async throws {
        let luna = integration()
        let ap = SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-OLD", bluetooth: true)
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, name: "A cam", advertisedName: "Luna 1A2B",
            model: LunaProtocol.model, routes: [ap], extras: ["lastSetup": "wifi"])
        let events = luna.connect(.saved(saved, route: ap.id))
        try await port.waitForActivity { !port.connects.isEmpty }
        try #require(port.connects.map(\.id) == [camera])
        port.finishConnect()
        var record: SavedCamera?
        for await case .connected(let camera) in events { record = camera.saved }
        // Camera Wi-Fi leaves the camera on its own access point, so the legacy move marker goes.
        #expect(record?.name == "A cam" && record?.routes == [ap] && record?.extras == [:])
        #expect(port.routes == [.cameraWiFi(restoreAccessPoint: true)], "main's lastSetup may have moved it")
        #expect(record?.device == nil, "no serial was read")
    }

    // MARK: Wi-Fi and hotspot setups (station mode)

    func station(_ ssid: String, _ password: String, hotspot: Bool = false) -> LunaRoute {
        .station(LunaStationNetwork(ssid: ssid, password: password, hotspot: hotspot))
    }

    @Test func theLunaOffersWiFiAndHotspotSetups() {
        for profile in integration().profiles {
            #expect(profile.addableRoutes == [.infrastructureNetwork, .phoneHotspot])
            #expect(profile.routes == [.cameraAccessPoint, .infrastructureNetwork, .phoneHotspot])
        }
    }

    /// Add setup › Wi-Fi: the camera moves onto the network over Bluetooth, the password is kept
    /// for later connects, the record remembers the move before it happens, and the new setup
    /// becomes the camera's preferred route once live.
    @Test func addingAWiFiSetupMovesTheCameraAndSavesTheSetup() async throws {
        let luna = integration()
        var stamped: [SavedCamera] = []
        luna.saveRecord = { stamped.append($0) }
        let ap = SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-1A2B", bluetooth: true)
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, advertisedName: "Luna 1A2B",
            model: LunaProtocol.model, routes: [ap], preferredRoute: ap.id)
        let events = luna.connect(
            .addRoute(saved, RouteDraft(kind: .infrastructureNetwork, network: "Studio", secret: "synthetic1")))
        try await port.waitForActivity { port.connects.count == 1 }
        #expect(port.routes == [station("Studio", "synthetic1")])
        #expect(port.stationPassword(for: "Studio", hotspot: false) == "synthetic1")
        let remembered = try #require(stamped.last)
        let wifi = try #require(remembered.routes.first { $0.kind == .infrastructureNetwork })
        #expect(wifi.key == "wifi" && wifi.network == "Studio" && wifi.bluetooth)
        #expect(remembered.preferredRoute == wifi.id, "remembered before the camera moves")
        port.emit(.phase(.joiningWiFi))
        port.emit(.phase(.openingVideo))
        port.finishConnect()
        var steps: [[ConnectionStep]] = []
        var notes: [String?] = []
        var record: SavedCamera?
        for await event in events {
            switch event {
            case .progress(let progress, _):
                steps.append(progress.steps)
                notes.append(progress.note)
            case .connected(let connected): record = connected.saved
            case .failed(let failure): Issue.record("failed: \(failure.code)")
            }
        }
        #expect(steps.allSatisfy { $0.map(\.title)[1] == "Moving the camera to Studio" })
        #expect(steps.first?.map(\.title)[2] == "Finding the camera")
        #expect(!notes.contains("Joining camera Wi-Fi…"), "the camera moves; the phone joins nothing of the camera's")
        let live = try #require(record)
        #expect(live.routes.map(\.kind) == [.cameraAccessPoint, .infrastructureNetwork])
        #expect(live.preferredRoute == live.routes[1].id && live.routes[0].network == "LUNA-1A2B")
    }

    @Test func aHotspotSetupMovesTheCameraOntoThisPhonesHotspot() async throws {
        let luna = integration()
        let saved = SavedCamera(id: camera.uuidString, integration: luna.id, advertisedName: "", model: "")
        let events = luna.connect(
            .addRoute(saved, RouteDraft(kind: .phoneHotspot, network: "Rig iPhone", secret: "synthetic2")))
        try await port.waitForActivity { port.connects.count == 1 }
        #expect(port.routes == [station("Rig iPhone", "synthetic2", hotspot: true)])
        port.finishConnect()
        var record: SavedCamera?
        for await case .connected(let connected) in events { record = connected.saved }
        let hotspot = try #require(record?.routes.first { $0.kind == .phoneHotspot })
        #expect(hotspot.key == "hotspot" && record?.preferredRoute == hotspot.id)
    }

    /// Multiview's add: a camera seen over Bluetooth (not yet saved) goes straight onto the shared
    /// network. The setup's password is kept, the record is saved once the camera moves (so a
    /// later connect can ask it back), and the connected record has the camera's own Wi-Fi and the
    /// setup, the setup preferred.
    @Test func aNearbyCameraConnectsStraightOntoAWiFiSetup() async throws {
        let luna = integration()
        var stamped: [SavedCamera] = []
        luna.saveRecord = { stamped.append($0) }
        let events = luna.connect(
            sighting(), onto: LunaStationNetwork(ssid: "Studio", password: "synthetic1", hotspot: false))
        try await port.waitForActivity { port.connects.count == 1 }
        #expect(port.connects.map(\.id) == [camera] && port.routes == [station("Studio", "synthetic1")])
        #expect(port.stationPassword(for: "Studio", hotspot: false) == "synthetic1")
        port.emit(.phase(.connecting))
        port.emit(.phase(.awaitingApproval))
        #expect(stamped.isEmpty, "nothing is saved before the camera moves")
        port.emit(.phase(.joiningWiFi))
        #expect(stamped.count == 1)
        let remembered = try #require(stamped.last)
        let wifi = try #require(remembered.routes.first { $0.kind == .infrastructureNetwork })
        #expect(remembered.id == camera.uuidString && remembered.preferredRoute == wifi.id, "remembered before the camera moves")
        port.joinedNetwork = "LUNA-1A2B"
        port.connectedSerial = "SN-LUNA"
        port.connectedModel = .ultra
        port.finishConnect()
        var connected: ConnectedCamera?
        for await case .connected(let camera) in events { connected = camera }
        let live = try #require(connected)
        #expect(live.session is LunaCameraSession)
        #expect(live.saved.routes.map(\.kind) == [.cameraAccessPoint, .infrastructureNetwork])
        #expect(live.saved.preferredRoute == live.saved.routes[1].id && live.saved.routes[1].network == "Studio")
        #expect(live.saved.routes[0].network == "LUNA-1A2B")
        #expect(live.saved.device == .durable("SN-LUNA", integration: luna.id))
        #expect(live.saved.advertisedName == "Luna 1A2B" && live.saved.model == "Luna Ultra")
    }

    /// A sighting the operator cannot reach or does not approve never becomes a saved camera: the
    /// attempt failed before the camera moved, so there is nothing to ask back later.
    @Test func aNearbyCameraThatFailsBeforeItMovesLeavesNoRecord() async throws {
        let luna = integration()
        var stamped: [SavedCamera] = []
        luna.saveRecord = { stamped.append($0) }
        let events = luna.connect(
            sighting(), onto: LunaStationNetwork(ssid: "Studio", password: "synthetic1", hotspot: false))
        try await port.waitForActivity { port.connects.count == 1 }
        port.emit(.phase(.connecting))
        port.emit(.phase(.awaitingApproval))
        port.finishConnect(throwing: ConnectionFailure.lunaHeldElsewhere)
        var failure: ConnectionFailure?
        for await case .failed(let failed) in events { failure = failed }
        #expect(failure?.reason == .heldElsewhere)
        #expect(stamped.isEmpty, "no record for a camera that never moved")

        // A network the camera cannot use fails on the network step, before Bluetooth starts.
        let unusable = LunaStationNetwork(ssid: "Studio", password: "short", hotspot: false)
        var checked: ConnectionFailure?
        do { try LunaStationJoin.check(unusable) } catch let refused as ConnectionFailure { checked = refused }
        let refused = try #require(checked)
        let again = luna.connect(sighting(), onto: unusable)
        try await port.waitForActivity { port.connects.count == 2 }
        port.finishConnect(throwing: refused)
        var code: String?
        for await case .failed(let failed) in again { code = failed.code }
        #expect(code == refused.code)
        #expect(stamped.isEmpty, "no record for a camera the network step never moved")
    }

    /// A sighting that is already a saved camera goes onto the network as an added setup on its
    /// own record: its camera Wi-Fi, its other setups and its serial stay. Without that record the
    /// target is refused, since a record made from the sighting would replace the saved one.
    @Test func aSavedNearbyCameraKeepsItsRecordOnANetwork() async throws {
        let luna = integration()
        var stamped: [SavedCamera] = []
        luna.saveRecord = { stamped.append($0) }
        var saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, advertisedName: "Luna 1A2B", model: "Luna Ultra")
        saved.routes = [
            SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-1A2B", bluetooth: true),
            SavedRoute(key: "hotspot", kind: .phoneHotspot, network: "Rig iPhone", bluetooth: true),
        ]
        saved.device = .durable("SN-LUNA", integration: luna.id)
        var nearby = sighting()
        nearby.savedID = saved.id
        let studio = LunaStationNetwork(ssid: "Studio", password: "synthetic1", hotspot: false)
        #expect(LunaIntegration.target(nearby, onto: studio) == nil)
        var refused: ConnectionFailure?
        for await case .failed(let failure) in luna.connect(nearby, onto: studio) { refused = failure }
        #expect(refused != nil && port.connects.isEmpty && stamped.isEmpty, "the saved camera is never replaced")

        let events = luna.connect(nearby, onto: studio, saved: saved)
        try await port.waitForActivity { port.connects.count == 1 }
        #expect(port.routes == [station("Studio", "synthetic1")])
        let remembered = try #require(stamped.last, "a saved camera's record remembers the move at once, as Add setup does")
        #expect(remembered.routes.map(\.kind) == [.cameraAccessPoint, .phoneHotspot, .infrastructureNetwork])
        #expect(remembered.device == saved.device)
        port.connectedSerial = "SN-LUNA"
        port.finishConnect()
        var connected: SavedCamera?
        for await case .connected(let camera) in events { connected = camera.saved }
        let live = try #require(connected)
        #expect(live.routes.map(\.kind) == [.cameraAccessPoint, .phoneHotspot, .infrastructureNetwork])
        #expect(live.routes[0].network == "LUNA-1A2B" && live.device == saved.device)
        #expect(live.preferredRoute == live.routes[2].id)
    }

    @Test func aNearbyCameraConnectsStraightOntoThisPhonesHotspot() async throws {
        let luna = integration()
        let events = luna.connect(
            sighting(), onto: LunaStationNetwork(ssid: "Rig iPhone", password: "synthetic2", hotspot: true))
        try await port.waitForActivity { port.connects.count == 1 }
        #expect(port.routes == [station("Rig iPhone", "synthetic2", hotspot: true)])
        port.finishConnect()
        var record: SavedCamera?
        for await case .connected(let connected) in events { record = connected.saved }
        let hotspot = try #require(record?.routes.first { $0.kind == .phoneHotspot })
        #expect(hotspot.network == "Rig iPhone" && record?.preferredRoute == hotspot.id)
    }

    @Test func aSetupThatCannotBeAddedNeverDialsTheCamera() async {
        let luna = integration()
        let saved = SavedCamera(id: camera.uuidString, integration: luna.id, advertisedName: "", model: "")
        let usb = await failure(of: luna.connect(.addRoute(saved, RouteDraft(kind: .usb))))
        #expect(usb?.reason == .unsupported)
        let unnamed = await failure(of: luna.connect(.addRoute(saved, RouteDraft(kind: .infrastructureNetwork))))
        #expect(unnamed?.reason == .unsupported)
        #expect(port.connects.isEmpty)
    }

    /// A saved Wi-Fi setup connects again with the password saved when it was added.
    @Test func aSavedWiFiSetupReconnectsWithItsSavedPassword() async throws {
        let luna = integration()
        port.saveStation(LunaStationNetwork(ssid: "Studio", password: "synthetic1", hotspot: false))
        let ap = SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-1A2B", bluetooth: true)
        let wifi = SavedRoute(key: "wifi", kind: .infrastructureNetwork, network: "Studio", bluetooth: true)
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, advertisedName: "Luna 1A2B", model: LunaProtocol.model,
            routes: [ap, wifi], preferredRoute: ap.id)
        let events = luna.connect(.saved(saved, route: wifi.id))
        try await port.waitForActivity { port.connects.count == 1 }
        #expect(port.routes == [station("Studio", "synthetic1")])
        port.finishConnect()
        var record: SavedCamera?
        for await case .connected(let connected) in events { record = connected.saved }
        #expect(record?.routes == [ap, wifi] && record?.preferredRoute == wifi.id)
    }

    /// A setup whose password this phone does not hold (a record from an older build) is no dead
    /// chip and never dials: it asks for the setup again or offers the camera's own Wi-Fi.
    @Test func aSetupWithoutItsPasswordAsksToEditIt() async throws {
        let luna = integration()
        let ap = SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-1A2B", bluetooth: true)
        let hotspot = SavedRoute(key: "hotspot", kind: .phoneHotspot, network: "Rig iPhone")
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, advertisedName: "Luna 1A2B", model: LunaProtocol.model,
            routes: [ap, hotspot], preferredRoute: hotspot.id)
        let failed = try #require(await failure(of: luna.connect(.saved(saved, route: hotspot.id))))
        #expect(failed.title == "Couldn’t connect over Rig iPhone")
        #expect(failed.actions == [.editRoute(hotspot.id), .retry, .useRoute(ap.id)])
        #expect(port.connects.isEmpty)
    }

    @Test func aFailedSetupOffersEditingItAndTheCameraWiFi() async throws {
        let luna = integration()
        let ap = SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-1A2B", bluetooth: true)
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, advertisedName: "Luna 1A2B", model: LunaProtocol.model,
            routes: [ap], preferredRoute: ap.id)
        let events = luna.connect(
            .addRoute(saved, RouteDraft(kind: .infrastructureNetwork, network: "Studio", secret: "wrongpass")))
        try await port.waitForActivity { port.connects.count == 1 }
        port.finishConnect(throwing: ConnectionFailure.luna(
            .notFound, "station.wrong-password", "The camera could not join “Studio”. Check the password.",
            phase: .joiningNetwork))
        let failed = try #require(await failure(of: events))
        #expect(failed.title == "Couldn’t connect over Studio")
        #expect(failed.message == "The camera could not join “Studio”. Check the password.")
        #expect(failed.actions.first.map { if case .editRoute = $0 { true } else { false } } == true)
        #expect(failed.actions.last == .useRoute(ap.id))
    }

    /// After a setup moved the camera, its own Wi-Fi asks it back to its access point first, and
    /// once live the camera Wi-Fi is preferred again.
    @Test func cameraWiFiAfterASetupRestoresTheAccessPoint() async throws {
        let luna = integration()
        let ap = SavedRoute(key: "ap", kind: .cameraAccessPoint, network: "LUNA-1A2B", bluetooth: true)
        let wifi = SavedRoute(key: "wifi", kind: .infrastructureNetwork, network: "Studio", bluetooth: true)
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, advertisedName: "Luna 1A2B", model: LunaProtocol.model,
            routes: [ap, wifi], preferredRoute: wifi.id)
        let events = luna.connect(.saved(saved, route: ap.id))
        try await port.waitForActivity { port.connects.count == 1 }
        #expect(port.routes == [.cameraWiFi(restoreAccessPoint: true)])
        port.finishConnect()
        var record: SavedCamera?
        for await case .connected(let connected) in events { record = connected.saved }
        #expect(record?.preferredRoute == ap.id)

        let nearby = luna.connect(.nearby(sighting()))
        try await port.waitForActivity { port.connects.count == 2 }
        #expect(port.routes.last == .cameraWiFi(restoreAccessPoint: false), "a camera never moved stays put")
        port.finishConnect()
        for await _ in nearby {}
    }

    @Test func typedFailuresKeepTheirCopy() async throws {
        // At the backend's own throw sites.
        do {
            try await LunaCameraBackend(useExistingNetwork: true).startScan()
            Issue.record("expected a failure off the camera network")
        } catch let failure as ConnectionFailure {
            #expect(failure.reason == .notFound && failure.actions == [.retry])
            #expect(failure.localizedDescription == "Join the Luna camera Wi-Fi on this device before opening the feed.")
            #expect(failure.code == "com.opencapture.insta360.luna.existing-network.absent")
        }
        do {
            _ = try await LunaCameraBackend().send(LunaProtocol.wifiCredentialsRequest)
            Issue.record("expected a closed link")
        } catch let failure as ConnectionFailure {
            #expect(failure.reason == .linkLost && failure.message == "The camera connection is not open.")
        }

        // Through an attempt: the phase it failed in is kept; an untyped error reads as .other.
        let luna = integration()
        let approval = luna.connect(.nearby(sighting()))
        port.emit(.phase(.awaitingApproval))
        try await port.waitForActivity { port.connects.count == 1 }
        port.finishConnect(throwing: ConnectionFailure(
            reason: .notApproved, title: "t", message: "Approval timed out.", actions: [.retry], code: "c"))
        let first = try #require(await failure(of: approval))
        #expect(first.reason == .notApproved && first.phase == .awaitingApproval)
        // Time-outs and dropped links read as OpenInstaCine has always shown them.
        #expect(first.message.hasPrefix("The camera didn't respond in time. Check Bluetooth, force quit the Insta360 app"))

        let other = luna.connect(.nearby(sighting()))
        try await port.waitForActivity { port.connects.count == 2 }
        port.finishConnect(throwing: URLError(.timedOut))
        let second = try #require(await failure(of: other))
        #expect(second.reason == .other && second.phase == .link)
        #expect(second.code == "com.opencapture.insta360.luna.unexpected")
        #expect(
            LunaIntegration.operatorMessage("Camera Wi-Fi disconnected")
                == "The camera ended the connection. Force quit the Insta360 app on every phone near the camera, then try again.")
        #expect(LunaIntegration.operatorMessage("The camera is no longer nearby.") == "The camera is no longer nearby.")
    }

    @Test func aNewerAttemptEndsTheOlder() async throws {
        let luna = integration()
        let a = luna.connect(.nearby(sighting()))
        try await port.waitForActivity { port.connects.count == 1 }
        let b = luna.connect(.nearby(sighting()))
        try await port.waitForActivity { port.connects.count == 2 }
        port.emit(.phase(.awaitingApproval))
        var eventsA = 0
        for await _ in a { eventsA += 1 }
        #expect(eventsA == 1, "only its own first progress")
        port.finishConnect()
        var phases: [ConnectionPhase] = []
        for await case .progress(let progress, _) in b { phases.append(progress.phase) }
        #expect(phases == [.link, .awaitingApproval])
    }

    @Test func replacingBeforeTheTaskStartsDoesNotConnectTheOldCamera() async throws {
        let luna = integration()
        let previous = luna.connect(.nearby(sighting()))
        var replacement = sighting()
        replacement.id = UUID().uuidString
        let current = luna.connect(.nearby(replacement))
        try await port.waitForActivity { !port.connects.isEmpty }
        try #require(port.connects.last?.id.uuidString == replacement.id)
        #expect(port.connects.map(\.id.uuidString) == [replacement.id])
        port.finishConnect()
        var connectedIDs: [String] = []
        for await case .connected(let camera) in current { connectedIDs.append(camera.saved.id) }
        #expect(connectedIDs == [replacement.id])
        for await event in previous {
            if case .connected = event { Issue.record("The replaced attempt connected") }
        }
    }

    @Test func cancellingTheConsumerDisconnects() async throws {
        let luna = integration()
        let events = luna.connect(.nearby(sighting()))
        try await port.waitForActivity { port.connects.count == 1 }
        let consumer = Task { for await _ in events {} }
        consumer.cancel()
        await consumer.value
        try await port.waitForActivity { port.disconnects == 1 }
    }

    /// Multiview's close asks each camera back onto its own Wi-Fi. One backend, one link: an
    /// attempt in flight ends first, and the backend's answer (here: still switching) is the
    /// caller's to retry.
    @Test func returningToTheAccessPointEndsAnAttemptAndAsksTheBackend() async throws {
        let luna = integration()
        let events = luna.connect(.nearby(sighting()))
        try await port.waitForActivity { port.connects.count == 1 }
        let busy = LunaAccessPointReturn.deferred(LunaAccessPointReturn.cameraBusy)
        port.accessPointReturns = [busy]
        let saved = SavedCamera(
            id: camera.uuidString, integration: luna.id, advertisedName: "Luna 1A2B", model: LunaProtocol.model)
        #expect(try await luna.returnToAccessPoint(saved) == busy)
        #expect(port.returns == [camera] && port.disconnects >= 1)
        for await case .connected in events { Issue.record("the ended attempt must not connect") }
        let unknown = SavedCamera(id: "AA:BB:CC:DD:EE:01", integration: luna.id, advertisedName: "", model: "")
        #expect(try await luna.returnToAccessPoint(unknown).isRetryable == false)
        #expect(port.returns == [camera], "a record that is no Luna camera id never reaches the backend")
    }

    @Test func forgetDropsTheSavedWiFiOnly() async {
        let luna = integration()
        await luna.forget(SavedCamera(id: camera.uuidString, integration: luna.id, advertisedName: "", model: ""))
        await luna.forget(SavedCamera(id: "AA:BB:CC:DD:EE:01", integration: luna.id, advertisedName: "", model: ""))
        #expect(port.forgotten == [camera])
    }

    func failure(of events: AsyncStream<ConnectionEvent>) async -> ConnectionFailure? {
        for await case .failed(let failure) in events { return failure }
        return nil
    }

    func describe(_ prompt: ConnectionPrompt) -> String {
        switch prompt {
        case .approveOnCamera(let text): "approve: \(text)"
        case .acceptNetworkJoin(let network, let text): "join \(network): \(text)"
        case .integration(let prompt): "integration: \(prompt.fallbackText)"
        }
    }
}
