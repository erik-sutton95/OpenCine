import Foundation
import OpenCineRelay
import Testing

/// A wire that stepped to revision 1 and lists one extension kind, as a deployed integration
/// profile does. State/command types are borrowed from the shared v1 schema.
private struct RevisedCodec: RelayWireCodec {
    typealias State = WatcherRelayState
    typealias FrameMetadata = WatcherRelayFrameMetadata
    typealias Command = WatcherRelayCommand
    typealias ControlToken = WatcherRelayControlToken
    typealias JoinDenied = WatcherRelayJoinDenied
    static let look: UInt8 = 0x06
    let profile = RelayWireProfile(
        serviceType: "_revised._tcp", version: 2, servedCameraTXTKey: "ch",
        watchableTXTKey: "w", acceptsPeerCodecDeclaration: true,
        messageKinds: RelayWireProfile.coreMessageKinds.union([look]), revision: 1)

    func videoDescription(of metadata: FrameMetadata) -> RelayVideoDescription {
        RelayVideoDescription(
            codec: metadata.codec, isKeyframe: metadata.isKeyframe,
            parameterSets: metadata.parameterSets)
    }
    func controlToken(holderName: String, holderIsRecipient: Bool) -> ControlToken {
        ControlToken(holderName: holderName, holderIsRecipient: holderIsRecipient)
    }
    func joinDenied(reason: String, passcodeRequired: Bool) -> JoinDenied {
        JoinDenied(reason: reason, passcodeRequired: passcodeRequired)
    }
}

@Suite struct RelayRevisionExtensionTests {
    @Test func helloFromBeforeRevisionsDecodesAsRevisionZeroAndRevisionZeroIsNeverWritten() throws
    {
        let codec = RevisedCodec()
        let old = try codec.decodeHello(Data(#"{"version":2,"hostName":"Old"}"#.utf8))
        #expect(old.revision == nil && old.declaredRevision == 0)
        let silent = try codec.encodeHello(.init(version: 2, hostName: "Old"))
        #expect(!String(decoding: silent, as: UTF8.self).contains("revision"))
        let declared = try codec.decodeHello(
            codec.encodeHello(.init(version: 2, hostName: "New", revision: 1)))
        #expect(declared.revision == 1 && declared.declaredRevision == 1)
        #expect(RelayWireProfile.sharedMonitor.revision == 0)
        #expect(RelayWireProfile.sharedMonitor.declaredRevision == nil)
        #expect(codec.profile.declaredRevision == 1)
        #expect(codec.profile.isExtensionKind(RevisedCodec.look))
        #expect(!codec.profile.isExtensionKind(0x02) && !codec.profile.isExtensionKind(0x07))
    }

    @Test func hostHelloDeclaresItsRevisionOnlyWhenTheWireStepped() throws {
        let revised = Rig<RevisedCodec>(codec: RevisedCodec())
        let peer = revised.peer()
        let hello = try #require(revised.payloads(kind: 1, peer: peer.id).first)
        #expect(try revised.codec.decodeHello(hello).revision == 1)

        let shared = Rig<SharedMonitorRelayCodec>(codec: SharedMonitorRelayCodec())
        let sharedPeer = shared.peer()
        let sharedHello = try #require(shared.payloads(kind: 1, peer: sharedPeer.id).first)
        #expect(!String(decoding: sharedHello, as: UTF8.self).contains("revision"))
    }

    @Test func extensionReachesOnlyPeersThatDeclaredItsRevision() throws {
        let rig = Rig<RevisedCodec>(codec: RevisedCodec())
        let first = Data("first".utf8)
        #expect(
            rig.owner.publishExtension(kind: RevisedCodec.look, payload: first, minimumRevision: 1))
        let old = rig.peer()
        try rig.hello(old, revision: nil)
        let current = rig.peer()
        try rig.hello(current, revision: 1)
        #expect(rig.payloads(kind: RevisedCodec.look, peer: old.id).isEmpty)
        #expect(rig.payloads(kind: RevisedCodec.look, peer: current.id) == [first])

        // Identical bytes are not resent; a change reaches only the peer that can read it.
        rig.owner.publishExtension(kind: RevisedCodec.look, payload: first, minimumRevision: 1)
        let second = Data("second".utf8)
        rig.owner.publishExtension(kind: RevisedCodec.look, payload: second, minimumRevision: 1)
        #expect(rig.payloads(kind: RevisedCodec.look, peer: current.id) == [first, second])
        #expect(rig.payloads(kind: RevisedCodec.look, peer: old.id).isEmpty)

        // A newer peer still receives a value gated on a revision it covers.
        let newer = rig.peer()
        try rig.hello(newer, revision: 3)
        #expect(rig.payloads(kind: RevisedCodec.look, peer: newer.id) == [second])
    }

    @Test func peerWaitingOnItsPasscodeReceivesNoExtensionUntilAuthorized() throws {
        let rig = Rig<RevisedCodec>(codec: RevisedCodec())
        rig.begin(passcode: "code")
        rig.owner.publishExtension(
            kind: RevisedCodec.look, payload: Data("look".utf8), minimumRevision: 1)
        let refused = rig.peer()
        try rig.hello(refused, revision: 1, passcode: "wrong")
        #expect(rig.payloads(kind: RevisedCodec.look, peer: refused.id).isEmpty)
        let admitted = rig.peer()
        #expect(rig.payloads(kind: RevisedCodec.look, peer: admitted.id).isEmpty)
        try rig.hello(admitted, revision: 1, passcode: "code")
        #expect(rig.payloads(kind: RevisedCodec.look, peer: admitted.id) == [Data("look".utf8)])
    }

    @Test func extensionOutlivesSourceRetirementButEndsWithTheBroadcast() throws {
        let rig = Rig<RevisedCodec>(codec: RevisedCodec())
        rig.owner.publishExtension(
            kind: RevisedCodec.look, payload: Data("look".utf8), minimumRevision: 1)
        rig.owner.retireSource()
        let afterRetire = rig.peer()
        try rig.hello(afterRetire, revision: 1)
        #expect(rig.payloads(kind: RevisedCodec.look, peer: afterRetire.id).count == 1)

        rig.begin(passcode: "")
        let nextBroadcast = rig.peer()
        try rig.hello(nextBroadcast, revision: 1)
        #expect(rig.payloads(kind: RevisedCodec.look, peer: nextBroadcast.id).isEmpty)
    }

    @Test func coreAndUnlistedKindsCannotBePublishedAsExtensions() {
        let rig = Rig<RevisedCodec>(codec: RevisedCodec())
        #expect(!rig.owner.publishExtension(kind: 0x02, payload: Data(), minimumRevision: 1))
        #expect(!rig.owner.publishExtension(kind: 0x07, payload: Data(), minimumRevision: 1))
        #expect(
            !rig.owner.publishExtension(kind: RevisedCodec.look, payload: Data(), minimumRevision: 0)
        )
        let shared = Rig<SharedMonitorRelayCodec>(codec: SharedMonitorRelayCodec())
        #expect(!shared.owner.publishExtension(kind: 0x06, payload: Data(), minimumRevision: 1))
    }

    private final class Rig<Codec: RelayWireCodec>: @unchecked Sendable {
        struct Sent {
            let peer: UUID
            let kind: UInt8
            let payload: Data
        }
        let codec: Codec
        let owner: RelayHostSession<Codec>
        var sent: [Sent] = []
        init(codec: Codec) {
            self.codec = codec
            owner = RelayHostSession(
                codec: codec,
                policy: .init(
                    introduction: .onAccept, sendsTokenOnHello: false,
                    verifiesAuthorizedHelloPasscode: false, ignoresMalformedPayloads: true,
                    boundsIntroductionStateWrites: false, versionMismatchReason: "version"),
                startsActive: true, execute: { $0() }, schedule: { _, _ in })
            owner.begin(hostName: "Host", cameraName: "Z", passcode: "", allowsControl: true)
            let profile = codec.profile
            owner.onSend = { [weak self] wire, peer, _ in
                guard let decoded = try? RelayStreamFraming.decode(from: wire, profile: profile)
                else { return }
                self?.sent.append(Sent(peer: peer, kind: decoded.kind, payload: decoded.payload))
            }
        }
        private var passcode = ""
        func begin(passcode: String) {
            self.passcode = passcode
            owner.begin(hostName: "Host", cameraName: "Z", passcode: passcode, allowsControl: true)
        }
        /// Installs a peer the way the Apple host does: authorized up front when no passcode.
        func peer() -> RelayHostSessionPeer {
            let peer = RelayHostSessionPeer()
            peer.delivery.authorized = passcode.isEmpty
            owner.install(peer)
            return peer
        }
        func hello(
            _ peer: RelayHostSessionPeer, revision: Int?, passcode: String? = nil
        ) throws {
            let payload = try codec.encodeHello(
                .init(
                    version: codec.profile.version, hostName: "Viewer", passcode: passcode,
                    revision: revision))
            try owner.handle(.init(kind: 1, payload: payload, consumedBytes: 0), from: peer)
        }
        func payloads(kind: UInt8, peer: UUID) -> [Data] {
            sent.filter { $0.kind == kind && $0.peer == peer }.map(\.payload)
        }
    }
}

@Suite struct RelayViewerLookPolicyTests {
    @Test func followHostIsTheDefaultAndStoredValuesAreStable() {
        #expect(RelayViewerLookChoice.defaultChoice == .followHost)
        #expect(RelayViewerLookChoice(storedValue: nil) == .followHost)
        #expect(RelayViewerLookChoice(storedValue: "sepia") == .followHost)
        #expect(RelayViewerLookChoice.allCases.map(\.rawValue) == ["followHost", "off", "own"])
        #expect(RelayViewerLookChoice(storedValue: "own") == .own)
    }

    @Test func availabilityFollowsTheHostRevisionAndTheLookItSent() {
        func availability(_ revision: Int?, has: Bool = false, usable: Bool = true)
            -> RelayHostLookAvailability
        {
            RelayViewerLookPolicy.availability(
                hostRevision: revision, requiredRevision: 1, hasLook: has, lookIsUsable: usable)
        }
        #expect(availability(nil) == .pending)
        #expect(availability(0) == .unsupported)
        #expect(availability(0, has: true) == .unsupported)
        #expect(availability(1) == .pending)
        #expect(availability(2, has: true) == .received)
        #expect(availability(1, has: true, usable: false) == .unusable)
    }

    @Test func followHostKeepsThisDevicesLookUntilTheHostsArrivesAndOverridesWin() {
        func decide(_ choice: RelayViewerLookChoice, _ host: RelayHostLookAvailability)
            -> RelayViewerLookDecision
        {
            RelayViewerLookPolicy.decide(choice: choice, host: host)
        }
        #expect(decide(.followHost, .received) == .init(source: .host, hostLookUnavailable: false))
        #expect(decide(.followHost, .pending) == .init(source: .own, hostLookUnavailable: false))
        #expect(decide(.followHost, .unsupported) == .init(source: .own, hostLookUnavailable: true))
        #expect(decide(.followHost, .unusable) == .init(source: .own, hostLookUnavailable: true))
        for host in [RelayHostLookAvailability.received, .pending, .unsupported, .unusable] {
            #expect(decide(.off, host) == .init(source: .none, hostLookUnavailable: false))
            #expect(decide(.own, host) == .init(source: .own, hostLookUnavailable: false))
        }
    }
}
