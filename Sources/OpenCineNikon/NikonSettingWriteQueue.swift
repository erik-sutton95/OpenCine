import Foundation
import OpenCineCore

/// A setting stays one operation even across several pump turns. Keep the whole property
/// footprint until the last readback so replacing a mode also supersedes its pending value.
@MainActor
final class NikonSettingWriteQueue {
    private final class Selection {
        let setting: NikonControlSetting?
        let writes: [PTPCameraPropertyWrite]
        let operation: OperationID?
        let admission: NikonCommandAdmission?
        var index = 0

        init(
            _ writes: [PTPCameraPropertyWrite], setting: NikonControlSetting?,
            operation: OperationID?, admission: NikonCommandAdmission?
        ) {
            self.writes = writes
            self.setting = setting
            self.operation = operation
            self.admission = admission
        }
    }

    private var pending: [Selection] = []
    private var active: Selection?
    var isEmpty: Bool { pending.isEmpty }

    func enqueue(
        _ writes: [PTPCameraPropertyWrite], setting: NikonControlSetting? = nil,
        operation: OperationID?, admission: NikonCommandAdmission?, session: NikonCameraSession
    ) {
        guard !writes.isEmpty else { return }
        pending.removeAll { old in
            guard
                (setting != nil && old.setting == setting)
                    || old.writes.contains(where: { step in
                        writes.contains { $0.property == step.property }
                    })
            else { return false }
            if let earlier = old.operation { session.operationDropped(earlier, superseded: true) }
            return true
        }
        pending.append(
            Selection(writes, setting: setting, operation: operation, admission: admission))
    }

    func drop(
        session: NikonCameraSession, keeping: (NikonCommandAdmission) -> Bool = { _ in false }
    ) {
        pending.removeAll { selection in
            if let admission = selection.admission, keeping(admission) { return false }
            if let operation = selection.operation { session.operationDropped(operation) }
            return true
        }
    }

    /// The next safe point checks queued admissions against its own link. A selection
    /// already started on another camera can never supply prerequisites on this one.
    func replacingLink(session: NikonCameraSession) -> NikonSettingWriteQueue {
        let next = NikonSettingWriteQueue()
        for selection in pending {
            if selection === active || selection.index > 0 {
                if let operation = selection.operation { session.operationDropped(operation) }
            } else {
                next.pending.append(selection)
            }
        }
        pending.removeAll()
        return next
    }

    /// A reentrant safe point cannot start a dependent step while its prerequisite is on the wire.
    func begin(session: NikonCameraSession) -> (
        PTPCameraPropertyWrite, OperationID?, NikonCommandAdmission?
    )? {
        guard active == nil else { return nil }
        while let next = pending.first {
            if let operation = next.operation, session.receipt(of: operation)?.isFinished != false {
                pending.removeFirst()
                continue
            }
            active = next
            return (next.writes[next.index], next.operation, next.admission)
        }
        return nil
    }

    func complete(verified: Bool) {
        defer { active = nil }
        guard let active, pending.first === active else { return }
        active.index += 1
        if !verified || active.index == active.writes.count { pending.removeFirst() }
    }
}
