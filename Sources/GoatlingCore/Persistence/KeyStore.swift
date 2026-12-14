import Foundation
import Darwin

public enum APIProvider: String, Sendable, CaseIterable { case openai, anthropic }
public actor KeyStore {
    private let directory: URL
    public init(directory: URL = AppPaths().root.appendingPathComponent("keys")) { self.directory = directory }
    public func read(_ provider: APIProvider) throws -> String? {
        let file = directory.appendingPathComponent(provider.rawValue)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let value = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
    public func isSet(_ provider: APIProvider) -> Bool {
        let file = directory.appendingPathComponent(provider.rawValue)
        return ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
    }
    public func write(_ value: String, for provider: APIProvider) throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { try clear(provider); return }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(directory.path, 0o700) == 0 else { throw POSIXError(.EACCES) }
        let file = directory.appendingPathComponent(provider.rawValue)
        let temp = directory.appendingPathComponent(UUID().uuidString)
        let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        defer { close(fd); try? fm.removeItem(at: temp) }
        let data = Data(value.utf8)
        guard data.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, $0.count) }) == data.count, fsync(fd) == 0 else { throw POSIXError(.EIO) }
        guard rename(temp.path, file.path) == 0 else { throw POSIXError(.EIO) }
    }
    public func clear(_ provider: APIProvider) throws {
        let file = directory.appendingPathComponent(provider.rawValue)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
