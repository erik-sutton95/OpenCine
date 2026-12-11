import Foundation

#if os(iOS)
import MonitorUI
import SwiftUI
#endif

/// What the Focus Panel's focus pull shows, as brand-free copy an app builds from its own pull:
/// up to a few marks with a hold each, PULL or SEQ, and whether a pull is running.
/// Kotlin twin: `MonitorFocusPullPanelState` in `camera-controls`.
public struct MonitorFocusPullPanelState: Equatable, Sendable {
    public struct Mark: Equatable, Sendable, Identifiable {
        public let id: Int
        /// The hold label ("2 s").
        public let hold: String
        /// The mark the pull is on or heading to.
        public let active: Bool
        /// AF answered out of focus at this mark.
        public let missed: Bool

        public init(id: Int, hold: String, active: Bool = false, missed: Bool = false) {
            self.id = id; self.hold = hold; self.active = active; self.missed = missed
        }
    }

    public let modes: [String]
    public let mode: Int
    public let marks: [Mark]
    public let holds: [String]
    /// NEW HOLD: the hold a new mark takes.
    public let newHold: String
    /// Taps on the picture add marks instead of moving the AF point.
    public let addingPoints: Bool
    public let running: Bool
    /// One transport line: what the pull is doing, or how to start one.
    public let status: String
    /// Why no pull can run now (MF, a mode not read yet); nil when one can.
    public let unavailable: String?
    /// The most marks a pull keeps.
    public let capacity: Int

    public init(
        modes: [String], mode: Int, marks: [Mark], holds: [String], newHold: String,
        addingPoints: Bool, running: Bool, status: String, unavailable: String?, capacity: Int
    ) {
        self.modes = modes; self.mode = mode; self.marks = marks; self.holds = holds
        self.newHold = newHold; self.addingPoints = addingPoints; self.running = running
        self.status = status; self.unavailable = unavailable; self.capacity = capacity
    }

    /// Run is offered: marks exist, nothing runs and the body has an AF mode to pull with.
    public var canRun: Bool { !running && !marks.isEmpty && unavailable == nil }
    /// Marks are edited only while no pull runs.
    public var editable: Bool { !running }
}

/// The operator's commands from the focus pull panel; the app owns the pull itself.
public struct MonitorFocusPullPanelActions {
    public let selectMode: (Int) -> Void
    public let setAddingPoints: (Bool) -> Void
    /// A mark's id and the hold label picked for it.
    public let setHold: (Int, String) -> Void
    public let setNewHold: (String) -> Void
    public let remove: (Int) -> Void
    public let clear: () -> Void
    public let run: () -> Void
    public let next: () -> Void
    public let stop: () -> Void
    /// Opens (true) or closes the setup editor.
    public let expand: (Bool) -> Void

    public init(
        selectMode: @escaping (Int) -> Void, setAddingPoints: @escaping (Bool) -> Void,
        setHold: @escaping (Int, String) -> Void, setNewHold: @escaping (String) -> Void,
        remove: @escaping (Int) -> Void, clear: @escaping () -> Void, run: @escaping () -> Void,
        next: @escaping () -> Void, stop: @escaping () -> Void, expand: @escaping (Bool) -> Void
    ) {
        self.selectMode = selectMode; self.setAddingPoints = setAddingPoints; self.setHold = setHold
        self.setNewHold = setNewHold; self.remove = remove; self.clear = clear; self.run = run
        self.next = next; self.stop = stop; self.expand = expand
    }
}

#if os(iOS)
/// The transport strip: status, then Run, or Next and Stop while a pull runs, and Edit.
/// Kotlin twin: `MonitorFocusPullTransport`.
public struct MonitorFocusPullTransport: View {
    private let state: MonitorFocusPullPanelState
    private let actions: MonitorFocusPullPanelActions

    public init(state: MonitorFocusPullPanelState, actions: MonitorFocusPullPanelActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: MonitorTheme.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("FOCUS PULL", bundle: .module).font(MonitorTheme.font(10, weight: .semibold)).tracking(0.6)
                    .foregroundStyle(MonitorTheme.muted)
                Text(state.modes.indices.contains(state.mode) ? state.modes[state.mode] : "")
                    .font(MonitorTheme.font(10, weight: .semibold)).foregroundStyle(MonitorTheme.accent)
                Spacer(minLength: 0)
                if !state.running {
                    Button(localized("Edit")) { actions.expand(true) }
                        .font(MonitorTheme.font(11, weight: .semibold)).foregroundStyle(MonitorTheme.text)
                        .accessibilityIdentifier("focusPull.edit")
                }
            }
            Text(state.unavailable ?? state.status)
                .font(MonitorTheme.font(11)).foregroundStyle(MonitorTheme.text)
                .lineLimit(2).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("focusPull.status")
            HStack(spacing: 8) {
                if state.running {
                    MonitorFocusPullButton(title: localized("Next"), identifier: "focusPull.next", action: actions.next)
                    MonitorFocusPullButton(
                        title: localized("Stop"), identifier: "focusPull.stop", tint: MonitorTheme.recording,
                        action: actions.stop)
                } else {
                    MonitorFocusPullButton(
                        title: localized("Run"), identifier: "focusPull.run", tint: MonitorTheme.accent, action: actions.run
                    )
                    .disabled(!state.canRun)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .monitorGlass(in: shape)
    }
}

/// The setup editor: PULL or SEQ, Add Points, one row per mark with its hold, NEW HOLD, Clear
/// and Run. Kotlin twin: `MonitorFocusPullSetup`.
public struct MonitorFocusPullSetup: View {
    private let state: MonitorFocusPullPanelState
    private let actions: MonitorFocusPullPanelActions

    public init(state: MonitorFocusPullPanelState, actions: MonitorFocusPullPanelActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: MonitorTheme.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("FOCUS PULL", bundle: .module).font(MonitorTheme.font(11, weight: .semibold)).tracking(0.6)
                    .foregroundStyle(MonitorTheme.text)
                Spacer(minLength: 0)
                Button(localized("Done")) { actions.expand(false) }
                    .font(MonitorTheme.font(11, weight: .semibold)).foregroundStyle(MonitorTheme.accent)
                    .accessibilityIdentifier("focusPull.done")
            }
            MonitorCaptureTabs(
                options: Array(state.modes.indices), selection: state.mode, title: { state.modes[$0] },
                identifier: { "focusPull.mode.\(state.modes[$0])" }, select: actions.selectMode)
            MonitorCaptureToggle(
                localized("Add points"),
                help: state.addingPoints
                    ? localized("Tap the picture to place marks, up to \(String(state.capacity)). Drag a mark to move it.")
                    : localized("Tap the picture to move the AF point as usual."),
                isOn: Binding(get: { state.addingPoints }, set: actions.setAddingPoints)
            )
            .disabled(!state.editable)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(Array(state.marks.enumerated()), id: \.element.id) { index, mark in
                        markRow(index: index, mark: mark)
                    }
                    if state.marks.isEmpty {
                        Text("No marks yet.", bundle: .module).font(MonitorTheme.font(10.5)).foregroundStyle(MonitorTheme.faint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            holdRow(title: localized("NEW HOLD"), selected: state.newHold, identifier: "focusPull.newHold") {
                actions.setNewHold($0)
            }
            if let unavailable = state.unavailable {
                Text(unavailable).font(MonitorTheme.font(10)).foregroundStyle(MonitorTheme.faint)
            }
            HStack(spacing: 8) {
                MonitorFocusPullButton(title: localized("Clear"), identifier: "focusPull.clear", action: actions.clear)
                    .disabled(state.marks.isEmpty || !state.editable)
                MonitorFocusPullButton(
                    title: localized("Run"), identifier: "focusPull.runSetup", tint: MonitorTheme.accent, action: actions.run
                )
                .disabled(!state.canRun)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .monitorGlass(in: shape)
    }

    private func markRow(index: Int, mark: MonitorFocusPullPanelState.Mark) -> some View {
        HStack(spacing: 6) {
            MonitorFocusPullMarkBadge(number: index + 1, active: mark.active, missed: mark.missed)
            holdRow(title: nil, selected: mark.hold, identifier: "focusPull.hold.\(index + 1)") {
                actions.setHold(mark.id, $0)
            }
            Button {
                actions.remove(mark.id)
            } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .foregroundStyle(MonitorTheme.muted)
            .accessibilityLabel(localized("Remove mark \(String(index + 1))"))
            .accessibilityIdentifier("focusPull.remove.\(index + 1)")
        }
        .disabled(!state.editable)
    }

    private func holdRow(
        title: String?, selected: String, identifier: String, pick: @escaping (String) -> Void
    ) -> some View {
        HStack(spacing: 4) {
            if let title {
                Text(title).font(MonitorTheme.font(9.5, weight: .semibold)).tracking(0.4)
                    .foregroundStyle(MonitorTheme.muted).frame(width: 64, alignment: .leading)
            }
            ForEach(state.holds, id: \.self) { hold in
                Button(hold.replacingOccurrences(of: " s", with: "")) { pick(hold) }
                    .font(MonitorTheme.font(10.5, weight: hold == selected ? .semibold : .regular))
                    .foregroundStyle(hold == selected ? MonitorTheme.accent : MonitorTheme.muted)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .accessibilityLabel(localized("Hold \(hold)"))
                    .accessibilityAddTraits(hold == selected ? .isSelected : [])
                    .accessibilityIdentifier("\(identifier).\(hold)")
            }
        }
        .disabled(!state.editable)
    }
}

/// A numbered mark, in the list and on the picture.
public struct MonitorFocusPullMarkBadge: View {
    private let number: Int
    private let active: Bool
    private let missed: Bool

    public init(number: Int, active: Bool, missed: Bool) {
        self.number = number
        self.active = active
        self.missed = missed
    }

    public var body: some View {
        Text("\(number)").font(MonitorTheme.font(11, weight: .semibold))
            .foregroundStyle(active ? MonitorTheme.onAccent : MonitorTheme.text)
            .frame(width: 24, height: 24)
            .background(Circle().fill(active ? MonitorTheme.accent : Color.black.opacity(0.55)))
            .overlay(
                Circle().strokeBorder(
                    missed ? MonitorTheme.recording : MonitorTheme.accent.opacity(active ? 0 : 0.9),
                    lineWidth: 1.5))
            .accessibilityLabel(missed ? localized("Mark \(String(number)), missed focus") : localized("Mark \(String(number))"))
    }
}

/// The marks on the picture. The app places each at its screen point (it knows the picture's
/// mirroring and de-squeeze) and maps a finished drag back. Kotlin twin: `MonitorFocusPullMarks`.
public struct MonitorFocusPullMarks: View {
    public struct Placed: Equatable, Identifiable {
        public let id: Int
        public let number: Int
        public let point: CGPoint
        public let active: Bool
        public let missed: Bool

        public init(id: Int, number: Int, point: CGPoint, active: Bool, missed: Bool) {
            self.id = id; self.number = number; self.point = point; self.active = active; self.missed = missed
        }
    }

    private let marks: [Placed]
    private let draggable: Bool
    private let onMove: (Int, CGPoint) -> Void
    @State private var dragging: (id: Int, point: CGPoint)?

    /// `onMove` receives the mark's id and its dropped point in this view's coordinates.
    public init(marks: [Placed], draggable: Bool, onMove: @escaping (Int, CGPoint) -> Void) {
        self.marks = marks
        self.draggable = draggable
        self.onMove = onMove
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(marks) { mark in
                let point = dragging?.id == mark.id ? dragging?.point ?? mark.point : mark.point
                MonitorFocusPullMarkBadge(number: mark.number, active: mark.active, missed: mark.missed)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .position(point)
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
                            .onChanged { value in
                                guard draggable else { return }
                                dragging = (mark.id, value.location)
                            }
                            .onEnded { value in
                                guard draggable else { return }
                                dragging = nil
                                onMove(mark.id, value.location)
                            },
                        including: draggable ? .all : .none
                    )
                    .accessibilityIdentifier("focusPull.mark.\(mark.number)")
            }
        }
        .coordinateSpace(name: Self.space)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private static let space = "focusPullMarks"
}

private struct MonitorFocusPullButton: View {
    let title: String
    let identifier: String
    var tint: Color = MonitorTheme.text
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title.uppercased()).font(MonitorTheme.font(11, weight: .semibold)).tracking(0.44)
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}
#endif
