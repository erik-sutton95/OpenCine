#if os(iOS)
    import Foundation
    import MonitorPresentation
    import MonitorUI
    import OpenCineAppKit
    import OpenCineCameraVocabulary
    import OpenCineMedia
    import SwiftUI

    /// Complete popup and preparation presentation. Native exporter/account/route operations are
    /// bounded services of the preparation model, never a supplied whole page.
    public struct MonitorOperatorDeliveryScreen<
        Curve: Equatable & Sendable, Format: Equatable & Sendable,
        Project: Sendable, Context: Sendable, Lease: Sendable, Artwork: View
    >: View {
        private let model: MonitorDeliveryPreparationModel<Curve, Format, Project, Context, Lease>
        private let maxCardHeight: CGFloat
        private let onClose: () -> Void
        private let onBegin: (MonitorDeliveryPreparedRequest<Curve, Format, Project, Context, Lease>) -> Void
        private let remoteArtwork: () -> Artwork
        public init(
            model: MonitorDeliveryPreparationModel<Curve, Format, Project, Context, Lease>,
            maxCardHeight: CGFloat = 520, onClose: @escaping () -> Void,
            onBegin: @escaping (MonitorDeliveryPreparedRequest<Curve, Format, Project, Context, Lease>) -> Void,
            @ViewBuilder remoteArtwork: @escaping () -> Artwork
        ) {
            self.model = model
            self.maxCardHeight = maxCardHeight
            self.onClose = onClose
            self.onBegin = onBegin
            self.remoteArtwork = remoteArtwork
        }
        public var body: some View {
            @Bindable var model = model
            MonitorMediaDeliveryPanel(value: value, maxCardHeight: maxCardHeight, action: handle) {
                id in
                if id == MonitorDeliveryDestination.remoteUpload.rawValue {
                    remoteArtwork().foregroundStyle(
                        model.destinationEnabled(.remoteUpload) ? MonitorTheme.text : MonitorTheme.faint)
                } else if id == MonitorDeliveryPostExportAction.saveToPhotos.rawValue {
                    MonitorIcon.image.frame(width: 18, height: 18).foregroundStyle(MonitorTheme.text)
                } else {
                    MonitorIcon.share.frame(width: 18, height: 18).foregroundStyle(
                        MonitorTheme.text)
                }
            }
            .onAppear { model.start() }
            .onDisappear { model.close() }
            .alert(localized("New \(serviceName) project"), isPresented: $model.showCreateProject) {
                TextField(localized("Project name"), text: $model.newProjectName)
                Button(localized("Cancel"), role: .cancel) { model.newProjectName = "" }
                Button(localized("Create")) { model.createProject() }
                    .disabled(
                        model.newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
            } message: {
                Text("Creates a blank project in your workspace.", bundle: .module)
            }
            .alert(localized("Leave camera Wi‑Fi?"), isPresented: $model.showHopConfirmation) {
                Button(localized("Cancel"), role: .cancel) {}
                Button(localized("Hop")) { model.hopToInternet() }
            } message: {
                Text(
                    "We'll hop to home Wi‑Fi or cellular so you can sign in and pick a project. The camera reconnects automatically when you're done.", bundle: .module
                )
            }
        }
        private var serviceName: String {
            model.remotePresentation?.displayName ?? localized("Upload service")
        }
        private var value: MonitorMediaDeliveryValue {
            typealias Value = MonitorMediaDeliveryValue
            let selection = model.selection
            let remote = model.remoteFacts
            var notices: [Value.Notice] = []
            if let cached = selection.cachedCount, cached < selection.files.count {
                let missing = selection.files.count - cached
                if selection.connected == true {
                    notices.append(
                        .init(String(localized: "\(missing) on-camera clip(s) will be cached from the camera first.", bundle: .module)))
                } else if selection.connected == false {
                    notices.append(
                        .init(
                            String(localized: "\(missing) on-camera clip(s) will be skipped; reconnect the camera to cache them.", bundle: .module)
                        ))
                }
            }
            let service: Value.Service?
            if model.destination != .remoteUpload {
                service = nil
            } else if model.internetGate {
                let message =
                    (remote?.savedProjectName).map {
                        String(localized: "\(serviceName) needs the internet. Hop off the camera's Wi-Fi to pick a project (currently “\($0)”) and upload; the camera reconnects automatically when you're done.", bundle: .module)
                    }
                    ?? localized("\(serviceName) needs the internet. Hop off the camera's Wi-Fi to sign in and pick a project; the camera reconnects automatically when you're done.")
                service = .internetGate(
                    heading: serviceName.uppercased(), message: message, busy: model.hopping)
            } else {
                service = .projects(
                    heading: localized("PROJECT"),
                    help: localized("Upload destination in your \(serviceName) workspace."),
                    signInNotice: remote?.connected == false
                        ? localized("Sign in to \(serviceName) from Settings → Storage to upload.") : nil,
                    loading: model.projectsLoading, error: model.projectsError,
                    choices: model.listing == nil
                        ? nil : model.uploadableProjects.map { .init(id: $0.id, label: $0.name) },
                    selectedID: model.selectedProjectID, selectedLabel: remote?.savedProjectName)
            }
            let footer: Value.Footer? =
                model.internetGate
                ? nil
                : .init(
                    summary: summary,
                    actionTitle: model.destination == .nativeShare && model.action == .saveToPhotos
                        ? localized("Save to Photos") : model.destination.actionTitle,
                    enabled: model.canContinue)
            return .init(
                selectionLabel:
                    clipCount(selection.files.count),
                notices: notices, destinations: destinations,
                upcoming: [
                    "Google Drive", "Dropbox", "NAS (SMB)", "LucidLink", "Backblaze B2",
                    "Vimeo Review",
                ],
                service: service, export: model.internetGate ? nil : export, footer: footer)
        }
        private var destinations: [MonitorMediaDeliveryValue.Destination] {
            let native = model.destination == .nativeShare
            let share = MonitorDeliveryDestination.nativeShare
            var result: [MonitorMediaDeliveryValue.Destination] = [
                .init(
                    id: share.rawValue, title: share.title(remoteDisplayName: nil),
                    subtitle: share.subtitle(remoteDisplayName: nil), enabled: model.destinationEnabled(share),
                    selected: native && model.action == .systemShare),
                .init(
                    id: MonitorDeliveryPostExportAction.saveToPhotos.rawValue, title: localized("Save to Photos"),
                    subtitle: localized("Into this device's photo library"), enabled: model.destinationEnabled(share),
                    selected: native && model.action == .saveToPhotos),
            ]
            if let remote = model.remoteFacts {
                let upload = MonitorDeliveryDestination.remoteUpload
                let enabled = model.destinationEnabled(upload)
                result.append(
                    .init(
                        id: upload.rawValue, title: serviceName,
                        subtitle: enabled || !model.selection.hasDeliverable
                            ? upload.subtitle(remoteDisplayName: serviceName)
                            : remote.configured == true
                                ? localized("Sign in from Settings → Storage first.")
                                : localized("Add credentials in Settings → Storage first."),
                        enabled: enabled, selected: !native))
            }
            return result
        }
        private var export: MonitorMediaDeliveryValue.Export? {
            let files = model.selection.files
            guard let configuration = model.configuration, let options = model.clipExportOptions else {
                // No exporter, or only stills: every file leaves exactly as recorded.
                return .init(
                    unchanged: model.selection.allStills
                        ? localized("Photos leave as the camera took them.")
                        : localized("Original: the camera file, unchanged."),
                    details: files.count == 1
                        ? files.first.map { .init(summary: $0.filename, filename: $0.filename) } : nil)
            }
            let look = configuration.look
            let offered = MonitorDeliveryLook.allCases.filter { model.lookAvailable($0) != nil }
            let filename = options.filename(configuration)
            return .init(
                look: offered.count > 1
                    ? .init(
                        "", help: lookHelp(look, options: options),
                        options: offered.map {
                            .init(id: $0.rawValue, label: lookLabel($0), enabled: model.lookAvailable($0) == true)
                        }, selectedID: look.rawValue) : nil,
                lookNotes: [
                    model.lookAvailable(.lut) == false ? localized("Pick a LUT in view assists to bake it in.") : nil,
                    model.lookAvailable(.log) == false ? options.convertUnavailableHelp : nil,
                ].compactMap { $0 },
                outputCurve: look == .log
                    ? .init(
                        localized("Output curve"),
                        options: options.curves.map { .init(id: $0.id, label: $0.label) },
                        selectedID: options.curves.first { $0.value == configuration.logTransform }?.id) : nil,
                bakeExposure: look == .lut && options.bakeExposureAvailable() != nil
                    ? .init(
                        localized("Bake exposure"),
                        help:
                            localized("Write the LUT exposure pull into the file so it matches the monitor. Off bakes the cube at 0.0."),
                        isOn: configuration.bakeLUTExposure,
                        enabled: options.bakeExposureAvailable() == true) : nil,
                quality: qualityChoices,
                details: .init(
                    summary: filename ?? localized("Names, format and metadata"), filename: filename,
                    format: formatChoices(configuration, options: options),
                    includeMetadata: .init(
                        localized("Include metadata"),
                        help: localized("Filename, capture date, and size (best-effort JSON sidecar)."),
                        isOn: configuration.includeMetadata),
                    reupload: model.offersReupload
                        ? .init(
                            localized("Re-upload already uploaded"),
                            help: localized("Skip clips already on \(serviceName) unless enabled."),
                            isOn: configuration.forceReupload) : nil))
        }
        private func lookLabel(_ look: MonitorDeliveryLook) -> String {
            switch look {
            case .asShot: localized("As shot")
            case .lut: localized("LUT baked in")
            case .log: localized("Convert log")
            }
        }
        private func lookHelp(
            _ look: MonitorDeliveryLook, options: MonitorDeliveryExportOptions<Curve, Format>
        ) -> String? {
            switch look {
            case .asShot: nil
            case .lut:
                options.lutLabel().map { localized("Writes \($0) into the picture.") }
                    ?? localized("Writes the selected LUT into the picture.")
            case .log: options.convertHelp
            }
        }
        private var qualityChoices: MonitorMediaDeliveryValue.Choices? {
            let levels = model.qualities
            guard !levels.isEmpty, let selected = model.configuration?.encodedQuality else { return nil }
            return .init(
                "", help: [qualityHelp(selected), sizeLabel].compactMap { $0 }.joined(separator: " · "),
                options: levels.map { .init(id: $0.rawValue, label: qualityLabel($0)) },
                selectedID: selected.rawValue)
        }
        private func qualityLabel(_ quality: MediaExportQuality) -> String {
            switch quality {
            case .original: localized("Original")
            case .high: localized("High")
            case .medium: localized("Medium")
            case .low: localized("Low")
            }
        }
        private func qualityHelp(_ quality: MediaExportQuality) -> String {
            switch quality {
            case .original:
                model.configuration?.keepsSourceFormat == true
                    ? localized("The camera file, unchanged")
                    : localized("The camera's picture and sound, not encoded again")
            case .high: localized("Full size, about the clip's own bit rate")
            case .medium: localized("Full size, about half the bit rate")
            case .low: localized("1080p, for sending and review")
            }
        }
        /// The size as it leaves: exact for untouched files, an estimate for encoded ones.
        private var sizeLabel: String? {
            guard let size = model.deliveredSize else { return nil }
            let bytes = size.bytes == 0 ? localized("0 B") : MediaClipFormatting.byteLabel(size.bytes)
            if !size.isComplete { return localized("At least \(bytes)") }
            let exact = model.clipExportOptions == nil || model.configuration?.encodedQuality ?? .original == .original
            return exact ? bytes : localized("About \(bytes)")
        }
        private func formatChoices(
            _ configuration: MonitorDeliveryExportConfiguration<Curve, Format>,
            options: MonitorDeliveryExportOptions<Curve, Format>
        ) -> MonitorMediaDeliveryValue.Choices? {
            guard configuration.look != .asShot || model.destination == .nativeShare,
                model.destination != .remoteUpload || options.formatsForRemoteUpload == true
            else { return nil }
            let source: [MonitorMediaDeliveryValue.Choice] =
                model.offersSourceFormat ? [.init(id: Self.sourceFormat, label: localized("Same as clip"))] : []
            return .init(
                localized("Format"), help: localized("MP4 opens in more apps; the picture is the same in both."),
                options: source + options.formats.map { .init(id: $0.id, label: $0.label) },
                selectedID: configuration.keepsSourceFormat
                    ? Self.sourceFormat : options.formats.first { $0.value == configuration.exportFormat }?.id)
        }
        private static var sourceFormat: String { "source" }
        private func clipCount(_ count: Int) -> String {
            count == 1 ? localized("1 clip") : localized("\(count) clips")
        }
        private var summary: String {
            let count = model.selection.files.count
            let look = model.clipExportOptions == nil ? .asShot : model.configuration?.look ?? .asShot
            let curve =
                look == .log
                ? model.exportOptions?.curves.first { $0.value == model.configuration?.logTransform }?.label : nil
            return [
                clipCount(count),
                sizeLabel ?? (look == .asShot ? localized("Size unavailable") : nil), curve ?? lookLabel(look),
            ].compactMap { $0 }.joined(separator: " · ")
        }
        private func handle(_ action: MonitorMediaDeliveryValue.Action) {
            switch action {
            case .close:
                model.close()
                onClose()
            case .begin:
                if let request = model.takeRequest() {
                    onClose()
                    onBegin(request)
                }
            case .hopToInternet: model.showHopConfirmation = true
            case .retryProjects: model.loadProjects()
            case .createProject:
                model.newProjectName = ""
                model.showCreateProject = true
            case .destination(let id):
                // Save to Photos is the native share with another ending.
                let photos = id == MonitorDeliveryPostExportAction.saveToPhotos.rawValue
                guard let value = photos ? .nativeShare : MonitorDeliveryDestination(rawValue: id) else { return }
                model.selectDestination(value)
                if value == .nativeShare { model.action = photos ? .saveToPhotos : .systemShare }
            case .option(let option, let on):
                switch option {
                case .bakeExposure: model.configuration?.bakeLUTExposure = on
                case .includeMetadata: model.configuration?.includeMetadata = on
                case .reupload: model.configuration?.forceReupload = on
                }
            case .selection(let selection, let id):
                switch selection {
                case .look: if let look = MonitorDeliveryLook(rawValue: id) { model.setLook(look) }
                case .quality: if let quality = MediaExportQuality(rawValue: id) { model.setQuality(quality) }
                case .outputCurve:
                    if let value = model.exportOptions?.curves.first(where: { $0.id == id })?.value
                    {
                        model.configuration?.logTransform = value
                    }
                case .format:
                    if id == Self.sourceFormat {
                        model.configuration?.keepsSourceFormat = true
                    } else if let value = model.exportOptions?.formats.first(where: { $0.id == id })?.value
                    {
                        model.configuration?.exportFormat = value
                    }
                case .project: model.selectProject(id)
                }
            }
        }
    }

    public struct MonitorOperatorDeliveryPopupOverlay<
        Curve: Equatable & Sendable, Format: Equatable & Sendable,
        Project: Sendable, Context: Sendable, Lease: Sendable, Artwork: View
    >: View {
        private let model: MonitorDeliveryPreparationModel<Curve, Format, Project, Context, Lease>
        private let onDismiss: () -> Void
        private let onBegin: (MonitorDeliveryPreparedRequest<Curve, Format, Project, Context, Lease>) -> Void
        private let remoteArtwork: () -> Artwork
        @Environment(\.monitorWindowGeometry) private var windowGeometry
        public init(
            model: MonitorDeliveryPreparationModel<Curve, Format, Project, Context, Lease>,
            onDismiss: @escaping () -> Void,
            onBegin: @escaping (MonitorDeliveryPreparedRequest<Curve, Format, Project, Context, Lease>) -> Void,
            @ViewBuilder remoteArtwork: @escaping () -> Artwork
        ) {
            self.model = model
            self.onDismiss = onDismiss
            self.onBegin = onBegin
            self.remoteArtwork = remoteArtwork
        }
        public var body: some View {
            GeometryReader { geo in
                let safeArea = OperatorPanelMetrics.resolvedDeviceSafeArea(
                    geo.safeAreaInsets, window: windowGeometry.safeArea)
                let cap = max(
                    0,
                    min(
                        geo.size.height * 0.86,
                        geo.size.height - safeArea.top - safeArea.bottom - 20))
                ZStack(alignment: .bottom) {
                    Color.black.opacity(0.42).ignoresSafeArea().onTapGesture {
                        model.close()
                        onDismiss()
                    }
                    MonitorOperatorDeliveryScreen(
                        model: model, maxCardHeight: cap, onClose: onDismiss, onBegin: onBegin,
                        remoteArtwork: remoteArtwork
                    )
                    .padding(.leading, safeArea.leading + 12).padding(
                        .trailing, safeArea.trailing + 12
                    )
                    .padding(.bottom, safeArea.bottom + 10)
                }.frame(width: geo.size.width, height: geo.size.height)
            }.ignoresSafeArea()
        }
    }

    /// The delivery popup of one selection (A2-74). The preparation model and its begin action
    /// are made once per `selectionID`, on first display, never by a parent's re-render; a new
    /// selection makes a new pair and the old model closes when its popup leaves. `make` returns
    /// nil when the selection's source is gone, which dismisses the popup.
    public struct MonitorOperatorDeliveryPopupHost<
        Curve: Equatable & Sendable, Format: Equatable & Sendable,
        Project: Sendable, Context: Sendable, Lease: Sendable, Artwork: View
    >: View {
        public typealias Preparation = MonitorDeliveryPreparationModel<
            Curve, Format, Project, Context, Lease
        >
        public typealias Made = (model: Preparation, begin: (Preparation.Request) -> Void)
        private let selectionID: AnyHashable
        private let make: @MainActor () -> Made?
        private let onDismiss: () -> Void
        private let remoteArtwork: () -> Artwork
        public init(
            selectionID: AnyHashable, make: @escaping @MainActor () -> Made?,
            onDismiss: @escaping () -> Void, @ViewBuilder remoteArtwork: @escaping () -> Artwork
        ) {
            self.selectionID = selectionID
            self.make = make
            self.onDismiss = onDismiss
            self.remoteArtwork = remoteArtwork
        }
        public var body: some View {
            MonitorOperatorDeliveryPopupBody(make: make, onDismiss: onDismiss, remoteArtwork: remoteArtwork)
                .id(selectionID)
        }
    }

    @MainActor private final class MonitorDeliveryLazyPreparation<Made> {
        private let make: @MainActor () -> Made?
        lazy var made: Made? = make()
        init(_ make: @escaping @MainActor () -> Made?) { self.make = make }
    }

    private struct MonitorOperatorDeliveryPopupBody<
        Curve: Equatable & Sendable, Format: Equatable & Sendable,
        Project: Sendable, Context: Sendable, Lease: Sendable, Artwork: View
    >: View {
        typealias Host = MonitorOperatorDeliveryPopupHost<Curve, Format, Project, Context, Lease, Artwork>
        // Building the holder is cheap and never calls `make`; SwiftUI keeps the first one.
        @State private var lazy: MonitorDeliveryLazyPreparation<Host.Made>
        private let onDismiss: () -> Void
        private let remoteArtwork: () -> Artwork
        init(
            make: @escaping @MainActor () -> Host.Made?, onDismiss: @escaping () -> Void,
            remoteArtwork: @escaping () -> Artwork
        ) {
            _lazy = State(wrappedValue: MonitorDeliveryLazyPreparation(make))
            self.onDismiss = onDismiss
            self.remoteArtwork = remoteArtwork
        }
        var body: some View {
            if let made = lazy.made {
                MonitorOperatorDeliveryPopupOverlay(
                    model: made.model, onDismiss: onDismiss, onBegin: made.begin,
                    remoteArtwork: remoteArtwork)
            } else {
                // The selection's source is gone: there is nothing to deliver, so leave.
                Color.clear.onAppear(perform: onDismiss)
            }
        }
    }
#endif
