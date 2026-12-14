import Foundation
public actor SettingsStore {
    private let paths: AppPaths
    public init(paths: AppPaths = AppPaths()) { self.paths = paths }
    public func load() throws -> AppSettings {
        guard FileManager.default.fileExists(atPath: paths.settings.path) else { return .init() }
        return try JSONCoding.decoder().decode(AppSettings.self, from: Data(contentsOf: paths.settings))
    }
    public func save(_ settings: AppSettings) throws { try AtomicFile.write(JSONCoding.encoder().encode(settings), to: paths.settings) }
}
