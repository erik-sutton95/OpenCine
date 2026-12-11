import Foundation
import MonitorPresentation

// Reset On-Screen Tool Positions (Settings > Display): each movable panel forgets its places in
// both orientations, saved and dragged this session, so it opens where it starts. Sizes and
// options stay. Kotlin twin: `MonitorAssistState.resetPanelPositions`.

@available(macOS 14, *)
extension MonitorScopePanelStore {
    public func resetPositions() {
        cancelDrag(slot: .landscape)
        cancelDrag(slot: .portrait)
        var next = options
        next.storedCenter = nil
        next.storedCenterPortrait = nil
        options = next
    }
}

@available(macOS 14, *)
extension MonitorAudioPreferenceStore {
    public func resetPositions() {
        options.landscapeCenter = nil
        options.portraitCenter = nil
        persist()
    }
}

@available(macOS 14, *)
extension MonitorFalseColorReferencePositionStore {
    public func resetPositions() {
        positions = MonitorFalseColorReferencePositions()
        persist()
    }
}

@available(macOS 14, *)
extension MonitorNDPreferenceStore {
    public func resetPositions() {
        position = nil
        positionPortrait = nil
        persist()
    }
}

@available(macOS 14, *)
extension MonitorTrafficLightsPreferenceStore {
    public func resetPositions() {
        position = nil
        positionPortrait = nil
        persist()
    }
}
