import Foundation
extension ProjectStore {
    public func loadAudio(project: UUID, clip: Clip) throws -> AnalyzedAudio? {
        let prefix = "audio/\(clip.id.uuidString)/"
        guard let data = try? readArtifact(project: project, relativePath: prefix + "analysis.json"),
              let analysis = try? JSONCoding.decoder().decode(ClipAudioAnalysis.self, from: data),
              analysis.schemaVersion == 1, analysis.sourceHash == clip.media.fingerprint.quickHash,
              let envelope = try? readArtifact(project: project, relativePath: prefix + "envelope.bin"),
              envelope.count == analysis.frameCount else { return nil }
        return .init(analysis: analysis, envelope: Array(envelope))
    }
    public func saveAudio(_ audio: AnalyzedAudio, project: UUID, clip: UUID) throws {
        let prefix = "audio/\(clip.uuidString)/"
        try writeArtifact(Data(audio.envelope), project: project, relativePath: prefix + "envelope.bin")
        try writeArtifact(JSONCoding.encoder().encode(audio.analysis), project: project, relativePath: prefix + "analysis.json")
    }
}
