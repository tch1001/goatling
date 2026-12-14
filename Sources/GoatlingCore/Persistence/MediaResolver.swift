import Foundation
import CryptoKit

public struct MediaResolution: Sendable {
    public var reference: MediaRef
    public var missing: Bool
    public var changed: Bool
}
public struct MediaResolver: Sendable {
    public init() {}
    public func fingerprint(_ url: URL) throws -> MediaFingerprint {
        let size = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var count = size.littleEndian
        withUnsafeBytes(of: &count) { hash.update(data: Data($0)) }
        hash.update(data: try file.read(upToCount: 1_048_576) ?? Data())
        try file.seek(toOffset: UInt64(max(0, size - 1_048_576)))
        hash.update(data: try file.read(upToCount: 1_048_576) ?? Data())
        return .init(fileSize: size, quickHash: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
    public func reference(_ url: URL) throws -> MediaRef {
        .init(path: url.path, bookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
              fingerprint: try fingerprint(url))
    }
    public func resolve(_ reference: MediaRef) -> MediaResolution {
        var resolved = reference
        var stale = false
        var url: URL?
        if let bookmark = reference.bookmark {
            url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        if url == nil || !FileManager.default.fileExists(atPath: url!.path) {
            url = URL(fileURLWithPath: reference.path)
        }
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            return .init(reference: reference, missing: true, changed: false)
        }
        resolved.path = url.path
        if stale { resolved.bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let changed = size != reference.fingerprint.fileSize && (try? fingerprint(url)) != reference.fingerprint
        return .init(reference: resolved, missing: false, changed: changed)
    }
}
