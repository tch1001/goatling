import Foundation

public struct AppPaths: Sendable {
    public let root: URL
    public static var commandLibraryRoot: URL? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--root"), args.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: (args[index + 1] as NSString).expandingTildeInPath)
    }
    public static var defaultRoot: URL {
        let args = CommandLine.arguments
        if !args.contains("--headless"), let index = args.firstIndex(of: "--root"), args.indices.contains(index + 1) {
            return URL(fileURLWithPath: (args[index + 1] as NSString).expandingTildeInPath)
        }
        if let override = ProcessInfo.processInfo.environment["GOATLING_LIBRARY_ROOT"] ?? ProcessInfo.processInfo.environment["GOATLING_DATA_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Goatling")
    }
    public init(root: URL = AppPaths.defaultRoot) {
        self.root = root
    }
    public var projects: URL { root.appendingPathComponent("Projects") }
    public var quarantine: URL { root.appendingPathComponent("Quarantine") }
    public var settings: URL { root.appendingPathComponent("settings.json") }
    public var logs: URL { root.appendingPathComponent("Logs") }
    public func project(_ id: UUID) -> URL { projects.appendingPathComponent(id.uuidString) }
}
