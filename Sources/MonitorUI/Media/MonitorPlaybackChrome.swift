#if os(iOS)
    import MonitorPresentation
    import SwiftUI

    /// The common floating action appearance for both playback and photo review.
    /// Glyphs remain injectable so host apps can supply their native icon catalog. A chip that is
    /// not `enabled` draws its glyph and title in the theme's faint tint, as the Compose twin
    /// `MonitorPlaybackActionChip` does.
    public struct MonitorPlaybackChip<Icon: View>: View {
        private let icon: Icon
        private let title: String?
        private let active: Bool
        private let destructive: Bool
        private let enabled: Bool

        public init(
            title: String? = nil, active: Bool = false, destructive: Bool = false,
            enabled: Bool = true, @ViewBuilder icon: () -> Icon
        ) {
            self.title = title
            self.active = active
            self.destructive = destructive
            self.enabled = enabled
            self.icon = icon()
        }

        public var body: some View {
            HStack(spacing: 7) {
                icon.frame(width: 18, height: 18)
                if let title {
                    Text(title).font(MonitorTheme.font(12, weight: .semibold)).tracking(0.4)
                }
            }
            .foregroundStyle(
                !enabled
                    ? MonitorTheme.faint
                    : destructive
                        ? MonitorTheme.recording
                        : active ? MonitorTheme.accent : MonitorTheme.text.opacity(0.86)
            )
            .padding(.horizontal, title == nil ? 13 : 14).frame(height: 44)
            .background(
                destructive
                    ? MonitorTheme.recording.opacity(0.12)
                    : active ? MonitorTheme.accent.opacity(0.22) : Color.clear,
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(
                        destructive
                            ? MonitorTheme.recording.opacity(0.4)
                            : active ? MonitorTheme.accent.opacity(0.5) : Color.clear,
                        lineWidth: 1)
            )
            .monitorGlass(in: RoundedRectangle(cornerRadius: 14), density: .compact)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    public struct MonitorMetadataRow: Identifiable, Equatable {
        public var id: String { label }
        public let label: String
        public let value: String
        public init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    /// A nonmodal, trailing clip inspector. Only facts provided by the host appear.
    public struct MonitorClipInfoPanel: View {
        private let rows: [MonitorMetadataRow]
        private let onClose: () -> Void
        public init(rows: [MonitorMetadataRow], onClose: @escaping () -> Void) {
            self.rows = rows
            self.onClose = onClose
        }

        public var body: some View {
            VStack(spacing: 0) {
                HStack {
                    Text(MonitorLocalization.text(MonitorPlaybackCopy.clipInformationTitle)).font(
                        MonitorTheme.font(9, weight: .bold)
                    ).tracking(1.8)
                    Spacer()
                    Button(action: onClose) {
                        MonitorIcon.x.frame(width: 12, height: 12)
                            .foregroundStyle(MonitorTheme.muted).frame(width: 44, height: 44)
                    }
                    .buttonStyle(MonitorButtonStyle()).accessibilityLabel(
                        MonitorLocalization.text(MonitorPlaybackCopy.closeClipInformation))
                }
                .padding(.leading, 12).overlay(alignment: .bottom) {
                    Divider().overlay(MonitorTheme.border)
                }
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(rows) { row in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(MonitorLocalization.text(row.label)).font(MonitorTheme.font(11, weight: .semibold))
                                    .foregroundStyle(MonitorTheme.muted).fixedSize()
                                Spacer(minLength: 0)
                                Text(row.label == "Availability" ? MonitorPlaybackSourceCopy.localized(row.value) : row.value).font(MonitorTheme.font(11)).foregroundStyle(
                                    MonitorTheme.secondary
                                )
                                .multilineTextAlignment(.trailing).textSelection(.enabled)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .overlay(alignment: .bottom) {
                                Divider().overlay(Color.white.opacity(0.04))
                            }
                        }
                    }
                }
                .monitorScrollFade()
            }
            .monitorGlass(in: RoundedRectangle(cornerRadius: 14), density: .information)
        }
    }
    package enum MonitorPlaybackSourceCopy {
        package static func localized(_ source: String) -> String {
            let separator = " · CACHING ORIGINAL "
            guard let range = source.range(of: separator) else { return MonitorLocalization.text(source) }
            let label = MonitorLocalization.text(String(source[..<range.lowerBound]))
            let caption = String(source[range.upperBound...])
            let caching = String(format: MonitorLocalization.text("CACHING ORIGINAL %@"), caption)
            return label + " · " + caching
        }
    }
#endif
