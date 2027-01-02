#if canImport(CoreVideo)
import CoreVideo
import Foundation
import Testing
import os

@testable import OpenCineApple

@Suite struct MonitorDecodeAdmissionTests {
    @Test func onlyTheCurrentRandomAccessPictureCanConfirmRecovery() {
        var chain = MonitorRandomAccess()
        chain.accept(3)
        chain.accept(6)
        #expect(!chain.losesReference(at: 5))
        #expect(chain.losesReference(at: 6))
        #expect(chain.losesReference(at: 7))
        #expect(!chain.confirm(3) && chain.decoded == nil)
        let confirmed = chain.confirm(6)
        #expect(confirmed)
        #expect(chain.decoded == 6)
    }

    @Test func lateScopesFollowOnlyTheirOwnPictureWhilePresentationIsStalled() {
        let queue = DispatchQueue(label: "opencine.test.present-mailbox")
        let output = LatestFrameMailbox(queue: queue)
        let deliveries = OSAllocatedUnfairLock(initialState: [String]())
        let old = output.reserve()
        let next = output.reserve()
        queue.suspend()
        output.enqueue(old) { deliveries.withLock { $0.append("old") } }
        output.enqueue(next) { deliveries.withLock { $0.append("picture") } }
        output.enqueue(next, supplement: true) { deliveries.withLock { $0.append("scopes") } }
        output.enqueue(old, supplement: true) { deliveries.withLock { $0.append("old scopes") } }
        queue.resume()
        queue.sync {}
        #expect(deliveries.withLock { $0 } == ["picture", "scopes"])
    }

    @Test func suspendedOutputCannotReachAReplacementOrClosedSink() {
        let frames = MonitorIdentityFrames()
        let deliveries = OSAllocatedUnfairLock(initialState: [Int]())
        frames.sink = { _ in deliveries.withLock { $0.append(1) } }
        let pending = frames.generation
        frames.sink = { [weak frames] _ in
            deliveries.withLock { $0.append(2) }
            frames?.sink = nil
        }
        let buffer = makeBuffer()
        frames.deliver(buffer, generation: pending)
        #expect(deliveries.withLock { $0.isEmpty })
        let current = frames.generation
        frames.deliver(buffer, generation: current)
        frames.deliver(buffer, generation: current)
        frames.sink = { _ in deliveries.withLock { $0.append(3) } }
        let retired = frames.generation
        frames.close()
        frames.deliver(buffer, generation: retired)
        #expect(deliveries.withLock { $0 } == [2])
    }
}
#endif
