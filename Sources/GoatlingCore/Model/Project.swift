import Foundation
public struct ProjectManifest: Codable, Sendable, Equatable, Identifiable {
    public var schemaVersion = 2
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var modifiedAt: Date
    public var clips: [Clip]
    public var edit: EditState
    public var settings: ProjectSettings
    public init(id: UUID = UUID(), name: String = "Untitled project", clips: [Clip] = [], settings: ProjectSettings = .init()) {
        self.id = id; self.name = name
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        createdAt = now; modifiedAt = now; self.clips = clips; edit = .init(); self.settings = settings
    }
    enum CodingKeys: CodingKey { case schemaVersion, id, name, createdAt, modifiedAt, clips, edit, settings }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        id = try c.decode(UUID.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        createdAt = try c.decode(Date.self, forKey: .createdAt); modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
        clips = try c.decode([Clip].self, forKey: .clips)
        edit = try c.decodeIfPresent(EditState.self, forKey: .edit) ?? .init()
        settings = try c.decodeIfPresent(ProjectSettings.self, forKey: .settings) ?? .init()
    }
}
