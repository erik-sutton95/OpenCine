import Foundation

/// A delivery screen projects host values and returns typed actions. It owns no files,
/// credentials, network route, export task or destination implementation.
public struct MonitorMediaDeliveryValue: Equatable, Sendable {
    public enum Option: Equatable, Sendable { case bakeExposure, includeMetadata, reupload }
    public enum Selection: Equatable, Sendable { case look, outputCurve, quality, format, project }
    public enum Action: Equatable, Sendable {
        case close, begin, hopToInternet, retryProjects, createProject
        case destination(String)
        case option(Option, Bool)
        case selection(Selection, String)
    }
    public struct Choice: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let enabled: Bool
        public init(id: String, label: String, enabled: Bool = true) {
            self.id = id
            self.label = label
            self.enabled = enabled
        }
    }
    public struct Notice: Equatable, Sendable {
        public let text: String
        public let accented: Bool
        public init(_ text: String, accented: Bool = false) {
            self.text = text
            self.accented = accented
        }
    }
    public struct Destination: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        /// What this destination does, or why it cannot be used now.
        public let subtitle: String
        public let enabled: Bool
        public let selected: Bool
        public init(id: String, title: String, subtitle: String, enabled: Bool, selected: Bool = false) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.enabled = enabled
            self.selected = selected
        }
    }
    public struct Toggle: Equatable, Sendable {
        public let title: String
        public let help: String
        public let isOn: Bool
        public let enabled: Bool
        public init(_ title: String, help: String, isOn: Bool, enabled: Bool = true) {
            self.title = title
            self.help = help
            self.isOn = isOn
            self.enabled = enabled
        }
    }
    public struct Choices: Equatable, Sendable {
        public let title: String
        public let help: String?
        public let options: [Choice]
        public let selectedID: String?
        public init(_ title: String, help: String? = nil, options: [Choice], selectedID: String?) {
            self.title = title
            self.help = help
            self.options = options
            self.selectedID = selectedID
        }
    }
    /// What is made of the clips: the picture, then how much of it is kept, then the file itself.
    public struct Export: Equatable, Sendable {
        public let look: Choices?
        /// Why a look that is shown cannot be picked for this selection.
        public let lookNotes: [String]
        public let outputCurve: Choices?
        public let bakeExposure: Toggle?
        public let quality: Choices?
        /// Said in place of quality choices where every file leaves exactly as recorded.
        public let unchanged: String?
        public let details: Details?
        public init(
            look: Choices? = nil, lookNotes: [String] = [], outputCurve: Choices? = nil,
            bakeExposure: Toggle? = nil, quality: Choices? = nil, unchanged: String? = nil,
            details: Details? = nil
        ) {
            self.look = look
            self.lookNotes = lookNotes
            self.outputCurve = outputCurve
            self.bakeExposure = bakeExposure
            self.quality = quality
            self.unchanged = unchanged
            self.details = details
        }
    }
    /// The settings most shares never touch, behind one row that says how they stand.
    public struct Details: Equatable, Sendable {
        public let summary: String
        public let filename: String?
        public let format: Choices?
        public let includeMetadata: Toggle?
        public let reupload: Toggle?
        public init(
            summary: String, filename: String? = nil, format: Choices? = nil,
            includeMetadata: Toggle? = nil, reupload: Toggle? = nil
        ) {
            self.summary = summary
            self.filename = filename
            self.format = format
            self.includeMetadata = includeMetadata
            self.reupload = reupload
        }
    }
    /// An internet-dependent destination supplies either a route gate or project facts.
    /// The host performs every route, auth and project operation returned by the screen.
    public enum Service: Equatable, Sendable {
        case internetGate(
            heading: String, message: String, busy: Bool, busyTitle: String = "Switching networks…")
        case projects(
            heading: String, help: String, signInNotice: String?, loading: Bool, error: String?,
            choices: [Choice]?, selectedID: String?, allowsCreation: Bool = true,
            selectedLabel: String? = nil)

        /// A listed ID takes precedence; a host can supply a known selection outside its choices.
        public var selectedProjectLabel: String? {
            guard
                case .projects(
                    _, _, _, _, _, let choices, let selectedID, _, let selectedLabel
                ) = self
            else { return nil }
            return choices?.first { $0.id == selectedID }?.label ?? selectedLabel
        }

    }
    public struct Footer: Equatable, Sendable {
        public let summary: String?
        public let actionTitle: String
        public let enabled: Bool
        public init(summary: String? = nil, actionTitle: String, enabled: Bool) {
            self.summary = summary
            self.actionTitle = actionTitle
            self.enabled = enabled
        }
    }
    public let selectionLabel: String
    public let notices: [Notice]
    public let destinations: [Destination]
    /// Services that come later, named together in one line.
    public let upcoming: [String]
    public let service: Service?
    public let export: Export?
    public let footer: Footer?
    public let status: String?
    public init(
        selectionLabel: String,
        notices: [Notice] = [], destinations: [Destination] = [], upcoming: [String] = [],
        service: Service? = nil, export: Export? = nil, footer: Footer? = nil, status: String? = nil
    ) {
        self.selectionLabel = selectionLabel
        self.notices = notices
        self.destinations = destinations
        self.upcoming = upcoming
        self.service = service
        self.export = export
        self.footer = footer
        self.status = status
    }
}

/// Progress copy and batch weighting belong to the delivery host. The screen displays them.
public struct MonitorMediaDeliveryProgressValue: Equatable, Sendable {
    public let status: String
    public let batch: String?
    public let fraction: Double
    public let preparing: Bool
    public let showsProgress: Bool
    public init(
        status: String, batch: String? = nil, fraction: Double, preparing: Bool,
        showsProgress: Bool? = nil
    ) {
        self.status = status
        self.batch = batch
        self.fraction = fraction
        self.preparing = preparing
        self.showsProgress = showsProgress ?? !preparing
    }
}
