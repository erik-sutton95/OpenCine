import Foundation

/// One private file beside its eventual destination. The owner discards it on failure
/// or retirement, under the same authority that admits publication. In particular a
/// retired cache writer must never clean a path after its directory has been rebound.
package struct StagedMediaFile: Sendable {
    package struct InvalidContents: Error {}

    package let url: URL

    package init(in directory: URL, pathExtension: String = "part") {
        let name = "." + UUID().uuidString
        url = directory.appendingPathComponent(pathExtension.isEmpty ? name : name + "." + pathExtension)
    }

    /// Native movie writers require an absent path with the destination's extension.
    package init(beside destination: URL) {
        self.init(in: destination.deletingLastPathComponent(), pathExtension: destination.pathExtension)
    }

    package func openWriter() throws -> FileHandle {
        guard !url.path.utf8.contains(0) else { throw CocoaError(.fileWriteInvalidFileName) }
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    package func write(_ data: Data) throws {
        let writer = try openWriter()
        try writer.write(contentsOf: data)
        try writer.close()
    }

    /// A root may be rebound only after its old staging names are gone.
    /// Never traverse a directory substituted for the staging file.
    package func removeIfPresent() throws {
        guard !url.path.utf8.contains(0) else { throw CocoaError(.fileWriteInvalidFileName) }
        if unlink(url.path) != 0, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    package func discard() { try? removeIfPresent() }

    package static func byteCount(at url: URL, manager: FileManager = .default) -> UInt64? {
        guard !url.path.utf8.contains(0), let facts = try? manager.attributesOfItem(atPath: url.path),
            facts[.type] as? FileAttributeType == .typeRegular
        else { return nil }
        return (facts[.size] as? NSNumber)?.uint64Value
    }

    /// Call after closing the writer and validating its contents. Recheck the file
    /// itself at publication. No delete-first or cross-volume copying fallback.
    package func commit(to destination: URL, replacing: Bool = true, byteCount: UInt64? = nil) throws {
        guard url.deletingLastPathComponent().path == destination.deletingLastPathComponent().path,
            !destination.path.utf8.contains(0)
        else { throw CocoaError(.fileWriteInvalidFileName) }
        guard let actual = Self.byteCount(at: url), byteCount.map({ $0 == actual }) ?? (actual > 0)
        else { throw InvalidContents() }
        try Task.checkCancellation()
        let result: Int32
        if replacing {
            result = rename(url.path, destination.path)
        } else {
            #if canImport(Darwin)
            result = renamex_np(url.path, destination.path, UInt32(RENAME_EXCL))
            #else
            result = link(url.path, destination.path)
            if result == 0 { discard() }
            #endif
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

extension MediaTransferReceipt {
    /// Whole-file sinks append contiguous bytes from offset zero. Catalog size and
    /// response length are independent constraints. Neither can shorten the other.
    package func confirms(_ written: UInt64, catalogSize: UInt64? = nil) -> Bool {
        guard written > 0, byteCount == written else { return false }
        if let expectedByteCount, expectedByteCount > 0, expectedByteCount != written { return false }
        if let catalogSize, catalogSize > 0, catalogSize != written { return false }
        return true
    }
}
