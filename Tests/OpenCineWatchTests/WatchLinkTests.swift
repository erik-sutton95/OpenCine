import Foundation
import OpenCineRelay
import Testing
@testable import OpenCineWatch

@MainActor @Suite struct WatchLinkTests {
    @Test func queuedReachabilitySurvivesMediaRetirementButNotDelegateReplacement() async {
        let phone = RelayWatchPhoneOwner<WatchRelayCodec, Int>(
            codec: WatchRelayCodec(), policy: .init(
                pacing: .init(profiles: [.init(maximumWidth: 320, qualityPercent: 50)],
                    roundTripThresholds: [], initialIndex: 0, initialRoundTripHint: 0.1, maximumSampleSeconds: 5),
                stateDelivery: .reachableMessage, maximumInFlight: 1, releasesOutstandingOnRetirement: true),
            now: { 0 }, send: { _, _, _ in }, encode: { _, _ in nil })
        phone.acceptLink(activated: true, reachable: true)
        let old = phone.source
        let gate = RelayWatchCallbackWindow(old)
        phone.onSourceRetired = { gate.publish($0) }
        let retired = RelayWatchCallbackWindow(old)
        await withCheckedContinuation { completed in
            gate.enqueueLink { phone.acceptLink(activated: true, reachable: false) }
            gate.enqueueLink {
                #expect(!phone.isReady && phone.source != old)
                phone.acceptLink(activated: true, reachable: true)
            }
            retired.enqueueLink { phone.acceptLink(activated: false, reachable: false) }
            retired.publish(nil)
            DispatchQueue.main.async { completed.resume() }
        }
        #expect(phone.isReady && gate.read() == phone.source)
    }
}
