#if os(iOS)
import MonitorPresentation
import MonitorUI
import SwiftUI

/// The focus accessory on the live surface, moved like the gimbal window: a drag previews
/// locally (`MonitorFloatingDrag`) and stores its centre for the current orientation on release;
/// the lock, a geometry change or leaving the surface cancels it and the panel returns to its
/// stored place. The expanded editor takes a regular drag, so its own controls keep theirs; the
/// compact transport follows the finger at once, and a tap still reaches its buttons.
/// Kotlin twin: `MonitorFocusAccessoryFrame` in `camera-controls`.
struct MonitorFocusAccessoryFrame: View {
    let accessory: MonitorOperatorFocusAccessoryViews
    let placement: MonitorFocusAccessoryLayout
    /// False under the interface lock: no drag starts and a running one cancels.
    let movable: Bool
    let acceptsTouches: Bool
    @State private var drag = MonitorFloatingDrag<MonitorScopePoint>()
    @State private var dragging = false
    @GestureState private var pointerActive = false

    var body: some View {
        let frame = drag.preview.map { placement.frame(center: $0) } ?? placement.frame
        Group {
            if placement.compact { accessory.compact } else { accessory.expanded(CGFloat(frame.height)) }
        }
        .frame(width: frame.width, height: frame.height, alignment: .top)
        .gesture(move, including: movable && !placement.compact ? .all : .subviews)
        .highPriorityGesture(move, including: movable && placement.compact ? .all : .subviews)
        .position(x: frame.midX, y: frame.midY)
        .allowsHitTesting(acceptsTouches)
        .onChange(of: movable) { _, now in if !now { cancel() } }
        .onChange(of: placement.bounds) { _, _ in cancel() }
        .onChange(of: placement.canvas) { _, _ in cancel() }
        .onChange(of: placement.compact) { _, _ in cancel() }
        .onChange(of: pointerActive) { _, active in if !active { cancel() } }
        .onDisappear { cancel() }
        .sensoryFeedback(trigger: dragging) { _, isDragging in
            isDragging ? .impact(flexibility: .rigid, intensity: 1) : nil
        }
    }

    private func cancel() {
        drag.cancel()
        dragging = false
    }

    private var move: some Gesture {
        DragGesture(minimumDistance: LiveGimbalCopy.dragSlop, coordinateSpace: .global)
            .updating($pointerActive) { _, active, _ in active = true }
            .onChanged { value in
                guard movable else { return }
                if !dragging {
                    dragging = true
                    drag.begin(at: placement.center)
                }
                guard let origin = drag.origin else { return }
                let shown = placement.frame(center: .init(
                    x: origin.x + Double(value.translation.width), y: origin.y + Double(value.translation.height)))
                drag.move(to: .init(x: shown.midX, y: shown.midY))
            }
            .onEnded { _ in
                dragging = false
                let slot = placement.slot
                drag.end { accessory.storePosition(placement.stored(center: $0), slot) }
            }
    }
}
#endif
