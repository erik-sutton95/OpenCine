#if canImport(Metal)
import Testing
@testable import OpenCineApple

@Suite struct MonitorAsyncFrameStateTests {
    private func frame(_ id: UInt64, epoch: UInt64 = 0) -> MonitorModelFrame {
        MonitorModelFrame(source: .init(epoch: epoch, generation: 1, lease: nil), id: id)
    }

    @Test func modelInputPublicationAndDelayedPresentationsNeverShareAWritableSlot() throws {
        var state = MonitorAsyncFrameState()
        let first = state.reserve(frame: frame(1), count: 3)
        let model = try #require(first.ticket)
        for id: UInt64 in 2...6 {
            #expect(state.reserve(frame: frame(id), count: 3).ticket == nil)
        }
        state.complete(model)
        #expect(state.reserve(slot: model.slot).ticket == nil)
        #expect(state.reserve(frame: frame(1), count: 3).ticket == nil)
        let held = state.acquireReady(for: frame(7))
        let duplicate = state.acquireReady(for: frame(7))
        #expect(held == model && duplicate == model)
        let next = state.reserve(frame: frame(7), count: 3)
        let second = try #require(next.ticket)
        #expect(second.slot != next.readyIndex)
        state.complete(second)
        let preview = state.reserve(frame: frame(8), count: 3)
        let third = try #require(preview.ticket)
        #expect(third.slot != model.slot && third.slot != second.slot)
        state.presentDirectly(third)
        state.release(model)
        #expect(state.reserve(frame: frame(9), count: 3).ticket == nil)
        state.release(model)
        let resumed = state.reserve(frame: frame(10), count: 3)
        #expect(resumed.ticket?.slot == model.slot)
        state.release(third)
    }

    @Test func resetAndSourceChangesRetireSameSizeOutputAndLateCompletions() throws {
        var state = MonitorAsyncFrameState()
        let initial = state.reserve(frame: frame(2), count: 3)
        let first = try #require(initial.ticket)
        state.complete(first)
        #expect(state.acquireReady(for: frame(1)) == nil)
        #expect(state.reserve(frame: frame(1), count: 3).ticket == nil)
        #expect(state.acquireReady(for: frame(3, epoch: 1)) == nil)
        let preview = state.reserve(frame: frame(2), count: 3, preview: true)
        let input = try #require(preview.ticket)
        #expect(input.slot != first.slot)
        state.presentDirectly(input)
        state.release(input)
        let work = state.reserve(frame: frame(3), count: 3)
        let old = try #require(work.ticket)
        state.reset()
        let fresh = state.reserve(frame: frame(4, epoch: 1), count: 3)
        let current = try #require(fresh.ticket)
        let accepted = state.complete(old)
        #expect(!accepted && state.readyIndex == nil)
        #expect(state.reserve(frame: frame(5, epoch: 1), count: 3).ticket == nil)
        state.cancel(current)
        #expect(state.reserve(frame: frame(6, epoch: 1), count: 3).ticket != nil)
    }
}
#endif
