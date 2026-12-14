import Foundation

public struct ProjectLoad: Sendable {
    public var manifest: ProjectManifest
    public var notice: String?
}
public actor ProjectStore {
    public let paths: AppPaths
    private var lastBackup: [UUID: Date] = [:]
    public init(paths: AppPaths = AppPaths()) { self.paths = paths }
    public func list() throws -> [UUID] {
        guard FileManager.default.fileExists(atPath: paths.projects.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: paths.projects, includingPropertiesForKeys: nil)
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
    }
    public func save(_ manifest: ProjectManifest) throws {
        guard manifest.schemaVersion == ProjectMigrations.currentVersion else { throw GoatlingError.newerSchema(manifest.schemaVersion) }
        let url = paths.project(manifest.id).appendingPathComponent("project.json")
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            // Never overwrite a project from a newer app, even if a caller holds stale state.
            try ProjectMigrations.validate(data)
            _ = try JSONCoding.decoder().decode(ProjectManifest.self, from: ProjectMigrations.migrate(data))
            let version = try ProjectMigrations.version(data)
            if version < ProjectMigrations.currentVersion {
                let original = url.deletingLastPathComponent().appendingPathComponent("project.v\(version).json")
                if !fm.fileExists(atPath: original.path) { try AtomicFile.write(data, to: original) }
            }
            if Date().timeIntervalSince(lastBackup[manifest.id] ?? .distantPast) >= 60 {
                try AtomicFile.write(data, to: url.appendingPathExtension("bak"))
                lastBackup[manifest.id] = Date()
            }
        }
        try AtomicFile.write(JSONCoding.encoder().encode(manifest), to: url)
    }
    private func decode(_ url: URL) throws -> ProjectManifest {
        let data = try Data(contentsOf: url)
        try ProjectMigrations.validate(data)
        return try JSONCoding.decoder().decode(ProjectManifest.self, from: ProjectMigrations.migrate(data))
    }
    public func load(_ id: UUID) async throws -> ProjectLoad {
        let url = paths.project(id).appendingPathComponent("project.json")
        do { return .init(manifest: try decode(url)) }
        catch GoatlingError.newerSchema(let v) { throw GoatlingError.newerSchema(v) }
        catch {
            do {
                let backup = try decode(url.appendingPathExtension("bak"))
                try quarantineManifest(id)
                try AtomicFile.write(JSONCoding.encoder().encode(backup), to: url)
                return .init(manifest: backup, notice: "Restored the previous good save. The damaged manifest was quarantined.")
            } catch GoatlingError.newerSchema(let v) { throw GoatlingError.newerSchema(v) }
            catch { return try await recover(id) }
        }
    }
    private func quarantineManifest(_ id: UUID) throws {
        let source = paths.project(id).appendingPathComponent("project.json")
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let directory = paths.quarantine.appendingPathComponent("\(id.uuidString)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: directory.appendingPathComponent("project.json"))
    }
    public func recover(_ id: UUID) async throws -> ProjectLoad {
        let fm = FileManager.default
        let directory = paths.project(id).appendingPathComponent("transcripts")
        let folders = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let files = folders.map { $0.appendingPathComponent("transcript.json") }.sorted {
            ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) <
            ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        var clips: [Clip] = []
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  let t = try? JSONCoding.decoder().decode(ClipTranscript.self, from: data), t.schemaVersion == 1 else { continue }
            var clip = try? await MediaProbe().probe(URL(fileURLWithPath: t.source.path))
            if clip == nil {
                clip = Clip(displayName: URL(fileURLWithPath: t.source.path).lastPathComponent, media: t.source,
                            video: nil, audio: nil, duration: t.words.last?.end ?? 0)
            }
            clip?.id = t.clipID; clip?.media = t.source; clip?.transcription = t.params
            if let clip { clips.append(clip) }
        }
        guard !clips.isEmpty else {
            let dest = paths.quarantine.appendingPathComponent("\(id.uuidString)-\(UUID().uuidString)")
            try fm.createDirectory(at: paths.quarantine, withIntermediateDirectories: true)
            if fm.fileExists(atPath: paths.project(id).path) { try fm.moveItem(at: paths.project(id), to: dest) }
            throw GoatlingError.unrecoverable("Project unreadable; preserved at \(dest.path)")
        }
        try quarantineManifest(id)
        let recovered = ProjectManifest(id: id, name: "Recovered project", clips: clips)
        try AtomicFile.write(JSONCoding.encoder().encode(recovered), to: paths.project(id).appendingPathComponent("project.json"))
        return .init(manifest: recovered, notice: "Recovered from transcript headers. Clip order is by file date; edits could not be recovered.")
    }
    public func writeArtifact(_ data: Data, project: UUID, relativePath: String) throws {
        try AtomicFile.write(data, to: artifactURL(project: project, relativePath: relativePath))
    }
    public func readArtifact(project: UUID, relativePath: String) throws -> Data {
        try Data(contentsOf: artifactURL(project: project, relativePath: relativePath))
    }
    private func artifactURL(project: UUID, relativePath: String) throws -> URL {
        guard !relativePath.hasPrefix("/"), !relativePath.split(separator: "/").contains("..") else {
            throw GoatlingError.invalid("Invalid artifact path")
        }
        return paths.project(project).appendingPathComponent(relativePath)
    }
    public func reuseArtifacts(project: UUID, from: UUID, to: UUID, media: MediaRef? = nil) throws {
        let fm = FileManager.default
        for kind in ["audio", "transcripts"] {
            let parent = paths.project(project).appendingPathComponent(kind)
            let source = parent.appendingPathComponent(from.uuidString)
            let dest = parent.appendingPathComponent(to.uuidString)
            if fm.fileExists(atPath: source.path), !fm.fileExists(atPath: dest.path) {
                try fm.copyItem(at: source, to: dest)
                if kind == "transcripts" {
                    let file = dest.appendingPathComponent("transcript.json")
                    if let data = try? Data(contentsOf: file), var transcript = try? JSONCoding.decoder().decode(ClipTranscript.self, from: data) {
                        transcript.clipID = to
                        if let media { transcript.source = media }
                        try AtomicFile.write(JSONCoding.encoder().encode(transcript), to: file)
                    }
                }
            }
        }
    }
    public func trash(_ id: UUID) throws {
        try FileManager.default.trashItem(at: paths.project(id), resultingItemURL: nil)
    }
}
