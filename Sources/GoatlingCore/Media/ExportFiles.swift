import Foundation
import Darwin

/// Shared by the native exporter and failure/cancellation tests. Only a completed,
/// validated export replaces a destination. A reservation prevents competing jobs
/// from deleting one another's partial files.
enum ExportFiles {
    // Keep the real container extension last ("out.partial.mp4"): AVFoundation picks the
    // file type from the extension, so "out.mp4.partial" cannot be reopened (-11828/-12847).
    static func partialURL(for destination: URL) -> URL {
        let ext = destination.pathExtension
        let stem = destination.deletingPathExtension().appendingPathExtension("partial")
        return ext.isEmpty ? stem : stem.appendingPathExtension(ext)
    }
    static func lockURL(for destination: URL) -> URL { partialURL(for: destination).appendingPathExtension("lock") }
    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private static func cleanPartial(_ partial: URL) throws {
        let fm = FileManager.default
        if exists(partial) { try fm.removeItem(at: partial) }
        for file in try fm.contentsOfDirectory(at: partial.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            where file.lastPathComponent.hasPrefix(partial.lastPathComponent + ".sb-") {
            try fm.removeItem(at: file)
        }
    }

    static func write<Value: Sendable>(
        to destination: URL, overwrite: Bool,
        operation: (URL) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard destination.isFileURL else { throw GoatlingError.invalid("Choose a local export destination.") }
        let partial = partialURL(for: destination), lock = lockURL(for: destination)
        let lease = try FileLease.acquire(lock)
        defer { withExtendedLifetime(lease) {} }
        let oldPartial = (try? partial.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map { $0 < FileLease.processStarted } ?? false
        if lease.recovered || oldPartial {
            try cleanPartial(partial)
        }
        guard !exists(partial) else {
            throw GoatlingError.invalid("A partial export already exists. Choose another destination or remove \(partial.lastPathComponent).")
        }
        guard overwrite || !exists(destination) else {
            throw GoatlingError.invalid("The destination already exists. Choose another name or explicitly replace it.")
        }
        if exists(destination) {
            let values = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw GoatlingError.invalid("The export destination must be a regular file.")
            }
        }
        // From this point only this transaction is permitted to create the partial.
        defer { try? cleanPartial(partial) }
        let value: Value
        do {
            value = try await operation(partial)
            try Task.checkCancellation()
        } catch {
            let original = error
            do { try cleanPartial(partial) }
            catch { throw GoatlingError.invalid("Export stopped, but the partial file could not be removed: \(partial.path). \(error.localizedDescription)") }
            throw original
        }
        guard (try partial.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
            throw GoatlingError.invalid("The encoder produced an empty file.")
        }
        let handle = try FileHandle(forWritingTo: partial)
        try handle.synchronize()
        try handle.close()
        if overwrite && exists(destination) {
            _ = try fm.replaceItemAt(destination, withItemAt: partial)
        } else {
            // moveItem refuses a destination created by someone else during encoding.
            try fm.moveItem(at: partial, to: destination)
        }
        let directory = open(destination.deletingLastPathComponent().path, O_RDONLY)
        if directory >= 0 { _ = fsync(directory); close(directory) }
        return value
    }
}
