import Foundation

public struct MultipartFile: Sendable {
    public let url: URL
    public let boundary: String
    public init(fields: [(String, String)], file: URL, directory: URL = FileManager.default.temporaryDirectory) throws {
        boundary = "Goatling-" + UUID().uuidString
        url = directory.appendingPathComponent("multipart-\(UUID().uuidString).body")
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw GoatlingError.invalid("Cannot create upload body.") }
        let out = try FileHandle(forWritingTo: url)
        do {
            func write(_ text: String) throws { try out.write(contentsOf: Data(text.utf8)) }
            for (name, value) in fields {
                try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
            }
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"chunk.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n")
            let input = try FileHandle(forReadingFrom: file); defer { try? input.close() }
            while let bytes = try input.read(upToCount: 1024 * 1024), !bytes.isEmpty { try out.write(contentsOf: bytes) }
            try write("\r\n--\(boundary)--\r\n"); try out.close()
        } catch { try? out.close(); try? FileManager.default.removeItem(at: url); throw error }
    }
    public func remove() { try? FileManager.default.removeItem(at: url) }
}
