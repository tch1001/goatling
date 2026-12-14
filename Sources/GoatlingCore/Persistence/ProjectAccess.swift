import Foundation

public final class ProjectLease: Sendable {
    private let lease: FileLease
    init(_ lease: FileLease) { self.lease = lease }
}
public struct OpenedProject: Sendable {
    public let loaded: ProjectLoad
    public let lease: ProjectLease?
    public var readOnly: Bool { lease == nil }
}
public extension ProjectStore {
    func inspect(_ id: UUID) throws -> ProjectManifest {
        let data = try Data(contentsOf: paths.project(id).appendingPathComponent("project.json"))
        try ProjectMigrations.validate(data)
        return try JSONCoding.decoder().decode(ProjectManifest.self, from: ProjectMigrations.migrate(data))
    }
    func open(_ id: UUID) async throws -> OpenedProject {
        let lease: ProjectLease
        do { lease = ProjectLease(try FileLease.acquire(paths.project(id).appendingPathComponent(".lock"))) }
        catch {
            return .init(loaded: .init(manifest: try inspect(id), notice: "Read-only: another Goatling instance is using this project, or its lock cannot be acquired."), lease: nil)
        }
        let loaded = try await load(id)
        try purgeOrphans(in: loaded.manifest)
        return .init(loaded: loaded, lease: lease)
    }
    func purgeOrphans(in project: ProjectManifest) throws {
        let fm = FileManager.default, live = Set(project.clips.map { $0.id.uuidString })
        for kind in ["audio", "transcripts", "analysis", "thumbs"] {
            let directory = paths.project(project.id).appendingPathComponent(kind)
            for file in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
                let name = kind == "thumbs" ? file.deletingPathExtension().lastPathComponent : file.lastPathComponent
                if UUID(uuidString: name) != nil, !live.contains(name) { try fm.removeItem(at: file) }
            }
        }
    }
}
public struct RelinkCandidate: Sendable {
    public let clip: Clip
    public let sameFingerprint: Bool
}
public extension MediaResolver {
    func relink(_ clip: Clip, to url: URL) async throws -> RelinkCandidate {
        var replacement = try await MediaProbe().probe(url)
        guard abs(replacement.duration - clip.duration) <= 0.1 else { throw GoatlingError.invalid("Replacement duration differs by more than 0.1 seconds. Import it as a new clip.") }
        let same = replacement.media.fingerprint == clip.media.fingerprint
        replacement.id = clip.id; replacement.transcription = clip.transcription
        return .init(clip: replacement, sameFingerprint: same)
    }
}
