import Testing
@testable import MonitorUI

@MainActor
@Suite struct MonitorScopeSlotsTests {
    @Test func delayedDrawProtectsItsTrailAndCoalescesMissedRevisions() async {
        let slots = MonitorScopeSlots()
        var published: [MonitorScopeSlots.Lease] = []
        slots.request(2) { published = $0 }
        let held = Set(published.map(\.index))
        var gpu = published
        slots.request(2) { published = $0 }
        #expect(held.isDisjoint(with: published.map(\.index)))

        let updates = AsyncStream<Int>.makeStream()
        slots.request(2) { _ in updates.continuation.yield(3) }
        slots.request(2) { leases in
            #expect(Set(leases.map(\.index)) == held)
            updates.continuation.yield(4)
        }
        // The current publication still owns its slots. The pending pair can
        // run only after the delayed command drops both of its old inputs.
        #expect(gpu.count == 2)
        gpu.removeAll()
        var iterator = updates.stream.makeAsyncIterator()
        #expect(await iterator.next() == 4)
        withExtendedLifetime(published) {}
    }
}
