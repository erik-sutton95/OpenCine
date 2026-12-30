#if os(iOS)
    import MonitorUI
    import PhotosUI
    import SwiftUI

    /// The operator's one-off problem report form on this app's reporting, copy and accent. Each app
    /// keeps its own Sentry sink and network glue (the SDK stays an app dependency); this only fills
    /// `ProblemReporting`, which sends once the upload gate allows it.
    public struct ProblemReportSheet<Privacy: View>: View {
        @Environment(\.dismiss) private var dismiss
        @State private var reporting: ProblemReporting
        private let isAvailable: Bool
        private let supportEmail: String
        private let accent: Color
        private let technicalDetails: () -> String
        private let privacy: (_ close: @escaping () -> Void) -> Privacy
        @State private var message = ""
        @State private var email = ""
        @State private var includeDetails = false
        @State private var details: String?
        @State private var error: String?
        @State private var submitted = false
        @State private var showPrivacy = false
        @State private var selectedImages: [PhotosPickerItem] = []
        @State private var images: [ProblemReportImage] = []
        @State private var preparingImages = false

        /// `technicalDetails` builds the reviewable diagnostics when the operator includes them;
        /// `privacy` is the reporting privacy page, closed with its argument.
        public init(
            reporting: ProblemReporting, isAvailable: Bool, supportEmail: String, accent: Color,
            technicalDetails: @escaping () -> String,
            @ViewBuilder privacy: @escaping (_ close: @escaping () -> Void) -> Privacy
        ) {
            _reporting = State(initialValue: reporting)
            self.isAvailable = isAvailable
            self.supportEmail = supportEmail
            self.accent = accent
            self.technicalDetails = technicalDetails
            self.privacy = privacy
        }

        public var body: some View {
            NavigationStack {
                reportForm
                    .font(MonitorTheme.font(15, weight: .regular))
                    .navigationTitle(localized("Report a problem")).navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(localized("Close")) { dismiss() }
                        }
                    }
                    .alert(
                        localized("Report unavailable"),
                        isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
                    ) {
                        Button(localized("OK")) { error = nil }
                    } message: {
                        Text(OpenCineAppKitLocalization.text(error ?? ""))
                    }
            }
            .task(id: selectedImages) {
                guard !selectedImages.isEmpty else { return }
                preparingImages = true
                defer { preparingImages = false }
                for item in selectedImages {
                    guard !Task.isCancelled, images.count < ProblemReportImage.maximumCount else {
                        break
                    }
                    do {
                        let image = try await item.loadTransferable(type: ProblemReportImage.self)
                        guard !Task.isCancelled else { return }
                        if let image {
                            images.append(image)
                        } else {
                            error = "Couldn't open this image. Please choose another."
                        }
                    } catch {
                        if !Task.isCancelled {
                            self.error =
                                "Couldn’t prepare this image. Please choose another photo or screenshot."
                        }
                    }
                }
                selectedImages = []
            }
            .tint(accent).preferredColorScheme(.dark)
            .sheet(isPresented: $showPrivacy) { privacy { showPrivacy = false } }
        }
        private var reportForm: some View {
            Form {
                if !reporting.status.isEmpty && reporting.pending == nil && !submitted {
                    Section { Text(reporting.status) }
                }
                if reporting.pending != nil || submitted {
                    Section {
                        Text(reporting.status).accessibilityIdentifier("support.report.status")
                        if let pending = reporting.pending {
                            Text("Report ID: \(pending.id)", bundle: .module).font(.caption).textSelection(.enabled)
                            Text(
                                "Keep the app open with internet access after leaving camera Wi-Fi. Unsent reports expire after 7 days.", bundle: .module
                            )
                            .font(.footnote).foregroundStyle(.secondary)
                            Button(
                                pending.accepted ? localized("Remove local copy") : localized("Remove unsent report"),
                                role: .destructive
                            ) {
                                do {
                                    try reporting.discard()
                                    submitted = false
                                } catch {
                                    self.error = "Couldn't remove this report. Please try again."
                                }
                            }
                        }
                    }
                } else {
                    Section(localized("What happened?")) {
                        TextEditor(text: $message).frame(minHeight: 110)
                            .accessibilityLabel(localized("What happened?"))
                            .onChange(of: message) { _, value in
                                message = String(value.prefix(4_000))
                            }
                        Text(
                            "Describe what you were doing and what went wrong. Please don’t include passwords or other sensitive information.", bundle: .module
                        )
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section(localized("Reply email (optional)")) {
                        TextField(localized("Email address"), text: $email)
                            .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                            .autocorrectionDisabled().accessibilityLabel(localized("Reply email (optional)"))
                            .onChange(of: email) { _, value in email = String(value.prefix(254)) }
                        Text("Include an address if you'd like us to contact you.", bundle: .module).font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        Toggle(localized("Include technical details"), isOn: $includeDetails)
                            .onChange(of: includeDetails) { _, include in
                                guard include else {
                                    details = nil
                                    return
                                }
                                details = technicalDetails()
                            }
                        Text(
                            "App and device versions, connection events and errors. No footage, screenshots or GPS location.", bundle: .module
                        )
                        .font(.footnote).foregroundStyle(.secondary)
                        if let details, includeDetails {
                            DisclosureGroup(localized("Review technical details")) {
                                Text(details).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }
                    }
                    imageSection
                    Section {
                        Text(
                            "Send this report to OpenCapture through Sentry to help improve the app. Your message, optional email and chosen images are included. This does not enable automatic reports.", bundle: .module
                        )
                        .font(.footnote)
                        Button(localized("Reporting privacy")) { showPrivacy = true }
                        if !isAvailable {
                            Text(
                                "Reporting isn't available in this build. Contact \(supportEmail).", bundle: .module
                            )
                        }
                        Button(localized("Send report")) {
                            do {
                                try reporting.submit(
                                    message: message, email: email,
                                    diagnostics: includeDetails ? details : nil, images: images)
                                images = []
                                submitted = true
                                includeDetails = false
                                message = ""
                                email = ""
                                details = nil
                            } catch { self.error = error.localizedDescription }
                        }
                        .disabled(
                            message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || !isAvailable || preparingImages
                                || !selectedImages.isEmpty
                        )
                        .accessibilityIdentifier("support.report.send")
                    }
                }
            }
        }
        private var imageSection: some View {
            Section(localized("Photos or screenshots (optional)")) {
                if images.count < ProblemReportImage.maximumCount {
                    PhotosPicker(
                        selection: $selectedImages,
                        maxSelectionCount: ProblemReportImage.maximumCount - images.count,
                        matching: .images
                    ) { Label(localized("Add photos or screenshots"), systemImage: "photo.badge.plus") }
                    .disabled(preparingImages)
                    .accessibilityIdentifier("support.report.images.add")
                }
                if preparingImages { ProgressView(localized("Preparing images…")) }
                ForEach(images) { image in
                    HStack {
                        if let preview = UIImage(data: image.jpeg) {
                            Image(uiImage: preview).resizable().scaledToFit().frame(height: 100)
                        }
                        Spacer()
                        Button(localized("Remove"), role: .destructive) {
                            images.removeAll { $0.id == image.id }
                        }
                        .disabled(preparingImages)
                        .accessibilityLabel(localized("Remove attached image"))
                    }
                }
                Text(
                    "Choose up to 3 images you have permission to share. Location metadata is removed. Images are sent only with this report.", bundle: .module
                )
                .font(.footnote).foregroundStyle(.secondary)
            }
        }

    }

    /// The first-launch ask for automatic reports (shown only when the build has a DSN).
    public struct ReliabilityConsentSheet<Privacy: View>: View {
        private let productName: String
        private let accent: Color
        /// Ink on the enable button's accent fill; nil keeps the system's.
        private let onAccent: Color?
        private let onChoice: (Bool) -> Void
        private let privacy: (_ close: @escaping () -> Void) -> Privacy
        @State private var showPrivacy = false

        public init(
            productName: String, accent: Color, onAccent: Color? = nil,
            onChoice: @escaping (Bool) -> Void,
            @ViewBuilder privacy: @escaping (_ close: @escaping () -> Void) -> Privacy
        ) {
            self.productName = productName
            self.accent = accent
            self.onAccent = onAccent
            self.onChoice = onChoice
            self.privacy = privacy
        }

        public var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Help improve \(productName)", bundle: .module).font(
                        MonitorTheme.font(23, weight: .semibold))
                    Text(
                        "Optional crash, error and feed-dropout reports are used only to improve the app's stability and reliability.", bundle: .module
                    )
                    Text(
                        "Reports go to OpenCapture through Sentry. No footage, screenshots or GPS location are included. You can turn this on or off later in System.", bundle: .module
                    )
                    .foregroundStyle(.secondary)
                    Button(localized("Reporting privacy")) { showPrivacy = true }
                    enableButton
                    Button(localized("Not now")) { onChoice(false) }
                        .buttonStyle(.bordered).accessibilityIdentifier(
                            "reliability.consent.decline")
                }
                .font(MonitorTheme.font(16, weight: .regular)).padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .monitorScrollFade()
            .tint(accent).preferredColorScheme(.dark)
            .presentationDetents([.medium, .large]).interactiveDismissDisabled()
            .sheet(isPresented: $showPrivacy) { privacy { showPrivacy = false } }
        }

        @ViewBuilder private var enableButton: some View {
            let button = Button(localized("Enable automatic reports")) { onChoice(true) }
                .buttonStyle(.borderedProminent)
            if let onAccent {
                button.foregroundStyle(onAccent).accessibilityIdentifier(
                    "reliability.consent.enable")
            } else {
                button.accessibilityIdentifier("reliability.consent.enable")
            }
        }
    }
#endif
