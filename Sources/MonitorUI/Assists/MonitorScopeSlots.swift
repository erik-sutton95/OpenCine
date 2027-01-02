import Foundation

/// A scope build owns each slot until the last publication, trail and GPU command
/// referencing it have all released their lease. Admission never waits for the GPU.
@MainActor
final class MonitorScopeSlots {
    final class Lease: Sendable {
        let index: Int
        private let recycle: @Sendable () -> Void

        fileprivate init(index: Int, recycle: @escaping @Sendable () -> Void) {
            self.index = index
            self.recycle = recycle
        }

        deinit { recycle() }
    }

    private var free: [Int]
    private var pending: (count: Int, start: ([Lease]) -> Void)?

    init(depth: Int = 4) {
        free = Array(0..<depth)
    }

    /// Reserve both densities together when a missed revision needs a new trail.
    func request(_ count: Int, start: @escaping ([Lease]) -> Void) {
        pending = (count, start)
        admit()
    }

    private func admit() {
        guard let pending, free.count >= pending.count else { return }
        self.pending = nil
        let leases = (0..<pending.count).map { _ in
            let index = free.removeLast()
            return Lease(index: index) { [weak self] in
                Task { @MainActor in
                    self?.free.append(index)
                    self?.admit()
                }
            }
        }
        pending.start(leases)
    }
}
