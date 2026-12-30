import Foundation
import OpenCineMedia

public enum MonitorDeliveryDestination: String, CaseIterable, Identifiable, Sendable {
    case nativeShare, remoteUpload
    public var id: String { rawValue }
    public func title(remoteDisplayName: String?) -> String {
        self == .nativeShare ? localized("Share") : remoteDisplayName ?? localized("Upload")
    }
    public var actionTitle: String { self == .nativeShare ? localized("Share") : localized("Upload") }
    public func subtitle(remoteDisplayName: String?) -> String {
        self == .nativeShare
            ? localized("AirDrop, Files and other apps")
            : localized("Upload to your \(remoteDisplayName ?? "remote") project")
    }
}
public enum MonitorDeliveryPostExportAction: String, Sendable { case systemShare, saveToPhotos }

/// The one picture choice of an export.
public enum MonitorDeliveryLook: String, CaseIterable, Sendable {
    case asShot, lut, log
}

/// Native curve and container choices remain typed source values.
public struct MonitorDeliveryExportConfiguration<Curve: Sendable, Format: Sendable>: Sendable {
    /// Off until the operator asks for it: a clip leaves as it was shot.
    public var bakeLUT = false
    public var bakeLUTExposure = true
    public var convertLog = false
    public var logTransform: Curve
    /// The container a changed file is written in. Naming one stops following each clip's own.
    public var exportFormat: Format { didSet { keepsSourceFormat = false } }
    /// Each clip keeps the container it was recorded in, so an untouched share is a byte copy.
    /// A host whose exporter can do this starts with it on; the popup then offers it.
    public var keepsSourceFormat = false
    /// The chosen level. Nil where the host's exporter has no levels; the popup then offers none.
    public var quality: MediaExportQuality?
    public var includeMetadata = true
    public var forceReupload = false
    public init(logTransform: Curve, exportFormat: Format) {
        self.logTransform = logTransform
        self.exportFormat = exportFormat
    }
    public var look: MonitorDeliveryLook {
        get { convertLog ? .log : bakeLUT ? .lut : .asShot }
        set {
            bakeLUT = newValue == .lut
            convertLog = newValue == .log
        }
    }
    /// The level the export runs at: a changed picture is never the original.
    public var encodedQuality: MediaExportQuality? { quality?.encoding(changesPicture: look != .asShot) }
}

/// The operator's last look and level, stored by the app. Nothing is written until a choice is made.
public struct MonitorDeliveryPreferences: @unchecked Sendable {
    // UserDefaults synchronizes its individual reads and writes.
    private let storage: UserDefaults
    private let lookKey: String
    private let qualityKey: String
    public init(storage: UserDefaults = .standard, prefix: String = "MonitorDelivery") {
        self.storage = storage
        lookKey = "\(prefix).Look"
        qualityKey = "\(prefix).Quality"
    }
    public var look: MonitorDeliveryLook? {
        get { storage.string(forKey: lookKey).flatMap(MonitorDeliveryLook.init) }
        nonmutating set { storage.set(newValue?.rawValue, forKey: lookKey) }
    }
    public var quality: MediaExportQuality? {
        get { storage.string(forKey: qualityKey).flatMap(MediaExportQuality.init) }
        nonmutating set { storage.set(newValue?.rawValue, forKey: qualityKey) }
    }
}

public struct MonitorDeliveryBatchProgress: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case preparing, caching, exporting, uploading, saving, switchingNetworks,
            awaitingPhotosAccess
    }
    public let destination: MonitorDeliveryDestination
    public let totalClips: Int
    public var clipIndex: Int
    public var clipFraction: Double
    public var isCaching: Bool
    public var isSwitchingNetworks: Bool
    public var filename: String?
    public var uploadCaption: String?
    public var stage: Stage = .preparing
    /// The camera download's speed while caching ("42 MB/s", "Stalled"); nil hides it.
    public var transferRate: String?
    public init(
        destination: MonitorDeliveryDestination, totalClips: Int, clipIndex: Int,
        clipFraction: Double, isCaching: Bool = false, isSwitchingNetworks: Bool = false,
        filename: String? = nil, uploadCaption: String? = nil
    ) {
        self.destination = destination
        self.totalClips = totalClips
        self.clipIndex = clipIndex
        self.clipFraction = clipFraction
        self.isCaching = isCaching
        self.isSwitchingNetworks = isSwitchingNetworks
        self.filename = filename
        self.uploadCaption = uploadCaption
    }
    public var overallFraction: Double {
        guard totalClips > 0 else { return 0 }
        return min(1, (Double(max(0, clipIndex - 1)) + clipFraction) / Double(totalClips))
    }
    public var isPreparingClip: Bool { clipFraction <= 0 }
    public var showsBusySpinner: Bool {
        isPreparingClip || isSwitchingNetworks || stage == .saving || stage == .awaitingPhotosAccess
    }
    public var percentText: String {
        isPreparingClip ? "" : localized("\(String(Int((overallFraction * 100).rounded())))%")
    }
    public func statusLine(uploadCaption: String? = nil) -> String {
        if isSwitchingNetworks { return localized("Switching networks…") }
        if stage == .awaitingPhotosAccess { return localized("Waiting for Photos access…") }
        if stage == .saving { return localized("Saving to Photos…") }
        let verb: String
        if isCaching {
            verb = isPreparingClip ? localized("Caching from camera…") : localized("Caching from camera")
        } else if destination == .nativeShare {
            verb =
                clipFraction > 0 && clipFraction < 0.95
                ? localized("Exporting") : isPreparingClip ? localized("Preparing…") : localized("Preparing to share")
        } else {
            verb =
                clipFraction > 0 && clipFraction < 0.45
                ? localized("Exporting")
                : isPreparingClip
                    ? localized("Preparing…") : uploadCaption ?? self.uploadCaption ?? localized("Uploading")
        }
        // Before the first byte the only reading is Stalled: it still shows.
        if isCaching, isPreparingClip, let transferRate { return localized("Caching from camera · \(transferRate)") }
        guard !isPreparingClip else { return verb }
        if isCaching, let transferRate { return "\(verb) \(percentText) · \(transferRate)" }
        return "\(verb) \(percentText)"
    }
}

public enum MonitorDeliveryBatchOutcome<Artifact: Sendable>: Sendable {
    case share(urls: [Artifact], metadataText: String?, stagingCleanupURL: Artifact?)
    case savedToPhotos(count: Int)
    case uploaded(summary: String)
    case failed(message: String)
}

/// A captured run/source predicate. Every use checks its owner again after host callbacks.
@MainActor public struct MonitorDeliveryAdmission: Sendable {
    private let current: @MainActor @Sendable () -> Bool
    public init(_ current: @escaping @MainActor @Sendable () -> Bool) { self.current = current }
    public func isCurrent() -> Bool { !Task.isCancelled && current() && !Task.isCancelled }
}

/// Only the existing Library/SDK acquisition owner supplies an original receipt.
@MainActor public struct MonitorDeliveryOriginalService<Record: Sendable> {
    public let available: @MainActor (Record) -> Bool
    public let acquire: @MainActor (Record) async -> Void
    public let progress: @MainActor (Record) -> Double?
    /// Whether the last acquisition of an uncached record ended because the camera stopped
    /// answering (the link died mid-transfer), rather than refusing or being unreachable.
    public let cameraStoppedResponding: @MainActor (Record) -> Bool
    /// The running acquisition's download speed, read with its progress; nil shows none.
    public let rate: @MainActor (Record) -> MediaTransferRate?
    public init(
        available: @escaping @MainActor (Record) -> Bool,
        acquire: @escaping @MainActor (Record) async -> Void,
        progress: @escaping @MainActor (Record) -> Double?,
        cameraStoppedResponding: @escaping @MainActor (Record) -> Bool = { _ in false },
        rate: @escaping @MainActor (Record) -> MediaTransferRate? = { _ in nil }
    ) {
        self.available = available
        self.acquire = acquire
        self.progress = progress
        self.cameraStoppedResponding = cameraStoppedResponding
        self.rate = rate
    }
}
@MainActor public struct MonitorDeliveryExportService<Record: Sendable, Artifact: Sendable> {
    public let prepare:
        @MainActor (Record, @escaping @MainActor @Sendable (Double) -> Void) async throws ->
            Artifact?
    /// Releases only the returned transient lease; borrowed originals use the default no-op.
    public let release: @MainActor (Artifact) async -> Void
    /// The cached original of a record delivered as-is (a still: no transcode, look or
    /// container change), or nil to export it. Originals are borrowed and never released.
    public let original: (@MainActor (Record) -> Artifact?)?
    public init(
        original: (@MainActor (Record) -> Artifact?)? = nil,
        prepare:
            @escaping @MainActor (Record, @escaping @MainActor @Sendable (Double) -> Void)
            async throws -> Artifact?
    ) {
        self.prepare = prepare
        self.release = { _ in }
        self.original = original
    }
    public init(
        original: (@MainActor (Record) -> Artifact?)? = nil,
        release: @escaping @MainActor (Artifact) async -> Void,
        prepare:
            @escaping @MainActor (Record, @escaping @MainActor @Sendable (Double) -> Void)
            async throws -> Artifact?
    ) {
        self.prepare = prepare
        self.release = release
        self.original = original
    }
}
/// Remote delivery could not cache every original before leaving the camera network.
public enum MonitorDeliveryCacheError: LocalizedError, Equatable, Sendable {
    case uncached(Int)
    /// The camera stopped answering while these originals were caching.
    case cameraStoppedResponding(Int)
    public var errorDescription: String? {
        switch self {
        case .uncached(let count): MonitorDeliveryBatchPolicy.cacheFailure(count)
        case .cameraStoppedResponding(let count):
            MonitorDeliveryBatchPolicy.cameraStoppedResponding(count)
        }
    }
}
public struct MonitorDeliveryShareFiles<Artifact: Sendable>: Sendable {
    public let urls: [Artifact]
    /// The "Include metadata" summary, shared as a text item beside the files.
    public let metadataText: String?
    public let cleanup: Artifact?
    public init(urls: [Artifact], metadataText: String? = nil, cleanup: Artifact? = nil) {
        self.urls = urls
        self.metadataText = metadataText
        self.cleanup = cleanup
    }
}
/// One OS insert per item, so a rejected item never discards the others (A2-56).
@MainActor public struct MonitorDeliveryPhotosService<Artifact: Sendable> {
    public let save: @MainActor (Artifact) async throws -> Bool
    public init(save: @escaping @MainActor (Artifact) async throws -> Bool) { self.save = save }
}
/// The existing OS authorization transaction, admitted before any cache or export work.
@MainActor public struct MonitorDeliveryPhotosAuthorizationService {
    public let isPending: @MainActor () -> Bool
    public let authorize: @MainActor () async throws -> Void
    public init(
        isPending: @escaping @MainActor () -> Bool,
        authorize: @escaping @MainActor () async throws -> Void
    ) {
        self.isPending = isPending
        self.authorize = authorize
    }
}
@MainActor public struct MonitorDeliveryUploadService<Artifact: Sendable> {
    public let progressCaption: String
    public let upload:
        @MainActor (Artifact, @escaping @MainActor @Sendable (Double) -> Void) async throws -> Void
    public init(
        progressCaption: String = localized("Uploading"),
        upload:
            @escaping @MainActor (Artifact, @escaping @MainActor @Sendable (Double) -> Void)
            async throws -> Void
    ) {
        self.progressCaption = progressCaption
        self.upload = upload
    }
}
/// The remote's record of confirmed uploads (A2-53): a record already uploaded is skipped
/// before any export unless the operator asks to re-upload; every confirmed upload is recorded.
@MainActor public struct MonitorDeliveryUploadHistory<Record: Sendable> {
    public let wasUploaded: @MainActor (Record) -> Bool
    public let recordUploaded: @MainActor (Record) -> Void
    public init(
        wasUploaded: @escaping @MainActor (Record) -> Bool,
        recordUploaded: @escaping @MainActor (Record) -> Void
    ) {
        self.wasUploaded = wasUploaded
        self.recordUploaded = recordUploaded
    }
}
/// Actual network lease operations, not a second route or reconnect owner.
@MainActor public struct MonitorDeliveryInternetService<Lease: Sendable> {
    public let needsHop: @MainActor () -> Bool
    /// Leaves the camera network; nil when the route refuses (another hop is running).
    public let begin: @MainActor () -> Lease?
    public let owns: @MainActor (Lease) -> Bool
    public let wait: @MainActor (Lease) async -> Bool
    public let restore: @MainActor (Lease) -> Void
    public let restoreEntered: @MainActor (Lease) async -> Void
    public init(
        needsHop: @escaping @MainActor () -> Bool, begin: @escaping @MainActor () -> Lease?,
        owns: @escaping @MainActor (Lease) -> Bool,
        wait: @escaping @MainActor (Lease) async -> Bool,
        restore: @escaping @MainActor (Lease) -> Void
    ) {
        self.needsHop = needsHop
        self.begin = begin
        self.owns = owns
        self.wait = wait
        self.restore = restore
        self.restoreEntered = { restore($0) }
    }
    public init(
        needsHop: @escaping @MainActor () -> Bool, begin: @escaping @MainActor () -> Lease?,
        owns: @escaping @MainActor (Lease) -> Bool,
        wait: @escaping @MainActor (Lease) async -> Bool,
        restoreEntered: @escaping @MainActor (Lease) async -> Void,
        restore: @escaping @MainActor (Lease) -> Void
    ) {
        self.needsHop = needsHop
        self.begin = begin
        self.owns = owns
        self.wait = wait
        self.restore = restore
        self.restoreEntered = restoreEntered
    }
}

public struct MonitorDeliveryBatchCounts: Sendable {
    public let prepared: Int
    public let uploaded: Int
    public let skipped: Int
    public let failed: Int
    public let uncached: Int
    public init(prepared: Int, uploaded: Int, skipped: Int, failed: Int, uncached: Int) {
        self.prepared = prepared
        self.uploaded = uploaded
        self.skipped = skipped
        self.failed = failed
        self.uncached = uncached
    }
}

/// The one batch policy every app runs (A2-56): a failing item never stops the others, Photos
/// access is asked before any cache or export work, and the outcome counts every item.
public enum MonitorDeliveryBatchPolicy {
    public static func cacheFailure(_ count: Int) -> String {
        localized("Couldn't cache \(count) clip(s) from the camera. Check the connection and try again.")
    }
    /// The link died mid-transfer: the camera stopped answering while caching.
    public static func cameraStoppedResponding(_ count: Int) -> String {
        localized("The camera stopped responding while caching \(count) clip(s). Reconnect and try again.")
    }
    public static let emptySelection = localized("Select at least one clip.")
    public static let internetFailure =
        localized("Couldn't reach the internet after leaving the camera's Wi‑Fi. Check cellular or home Wi‑Fi and try again.")
    /// The note shared beside a partial native share, or nil when every item was prepared.
    public static func nativeSummary(_ counts: MonitorDeliveryBatchCounts) -> String? {
        var parts: [String] = []
        if counts.failed > 0 { parts.append(localized("Prepared \(counts.prepared); \(counts.failed) failed.")) }
        if counts.uncached > 0 {
            parts.append(localized("\(counts.uncached) clip(s) couldn't be cached from the camera."))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    /// A Photos save that saved nothing or rejected an item fails with its exact counts.
    public static func photosFailure(saved: Int, failed: Int) -> String? {
        saved == 0 || failed > 0 ? localized("Saved \(String(saved)); \(String(failed)) couldn't be saved to Photos.") : nil
    }
}

extension MonitorDeliveryBatchOutcome {
    public func completion() -> MonitorDeliveryCompletion<Self, MonitorDeliveryShareFiles<Artifact>>
    {
        switch self {
        case .share(let urls, let metadataText, let cleanup):
            return .init(self, share: .init(urls: urls, metadataText: metadataText, cleanup: cleanup))
        case .savedToPhotos(let count):
            let toast = count == 1 ? localized("Saved 1 clip to Photos") : localized("Saved \(count) clips to Photos")
            return .init(self, toast: toast)
        case .uploaded(let summary): return .init(self, toast: summary)
        case .failed(let message): return .init(self, toast: message)
        }
    }
}
