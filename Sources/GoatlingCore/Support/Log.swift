import Foundation
import os

/// Only operational messages belong here; never keys, transcripts or response bodies.
public actor Log {
    public static let shared = Log(paths: AppPaths(root: AppPaths.commandLibraryRoot ?? AppPaths.defaultRoot))
    private let logger = Logger(subsystem: "com.goatling.app", category: "app")
    private let paths: AppPaths
    public init(paths: AppPaths = AppPaths()) { self.paths = paths }
    public func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: paths.logs, withIntermediateDirectories: true)
            let file = paths.logs.appendingPathComponent("goatling.log")
            if ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 1_000_000 {
                let old = paths.logs.appendingPathComponent("goatling.log.1")
                if fm.fileExists(atPath: old.path) { try fm.removeItem(at: old) }
                try fm.moveItem(at: file, to: old)
            }
            if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("\(Date().ISO8601Format()) \(message)\n".utf8))
        } catch { logger.error("Log write failed: \(error.localizedDescription, privacy: .public)") }
    }
}
