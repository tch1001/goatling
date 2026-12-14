import Foundation
public struct ProjectImporter: Sendable {
    public init() {}
    public func add(_ urls: [URL], to project: ProjectManifest, store: ProjectStore) async throws -> ProjectManifest {
        var updated = project
        for url in urls {
            try Task.checkCancellation()
            var clip = try await MediaProbe().probe(url)
            if let duplicate = updated.clips.first(where: { $0.media.fingerprint == clip.media.fingerprint }) {
                try await store.reuseArtifacts(project: project.id, from: duplicate.id, to: clip.id, media: clip.media)
                clip.transcription = (try? await store.loadTranscript(project: project.id, clip: clip.id))?.params
            }
            if let data = try? await Thumbnailer().jpeg(url) {
                try await store.writeArtifact(data, project: project.id, relativePath: "thumbs/\(clip.id.uuidString).jpg")
            }
            updated.clips.append(clip)
        }
        return updated
    }
}
