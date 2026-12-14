import Foundation

public extension ProjectStore {
    func hasLLMResult(project: UUID, clip: UUID) -> Bool {
        let directory = paths.project(project).appendingPathComponent("analysis/\(clip)")
        return ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []).contains { file in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file), let cached = try? JSONCoding.decoder().decode(CachedLLM.self, from: data) else { return false }
            return cached.schemaVersion == 1
        }
    }
    func loadTranscript(project: UUID, clip: UUID) throws -> ClipTranscript? {
        let relative = "transcripts/\(clip)/transcript.json"
        let url = paths.project(project).appendingPathComponent(relative)
        guard FileManager.default.fileExists(atPath: url.path) else {
            if FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path) { throw GoatlingError.invalid("Transcript unreadable. Re-transcribe explicitly to replace it.") }
            return nil
        }
        do {
            let transcript = try JSONCoding.decoder().decode(ClipTranscript.self, from: Data(contentsOf: url))
            guard transcript.schemaVersion == 1 else { throw GoatlingError.newerSchema(transcript.schemaVersion) }
            return transcript
        } catch {
            let corrupt = url.appendingPathExtension("corrupt")
            if !FileManager.default.fileExists(atPath: corrupt.path) { try FileManager.default.copyItem(at: url, to: corrupt) }
            throw GoatlingError.invalid("Transcript unreadable. Re-transcribe explicitly to replace it. The original is preserved.")
        }
    }
    func saveTranscript(_ transcript: ClipTranscript, project: UUID) throws {
        try writeArtifact(JSONCoding.encoder().encode(transcript), project: project, relativePath: "transcripts/\(transcript.clipID)/transcript.json")
        let audio = paths.project(project).appendingPathComponent("audio/\(transcript.clipID)")
        for file in (try? FileManager.default.contentsOfDirectory(at: audio, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "m4a" {
            try FileManager.default.removeItem(at: file)
        }
    }
    func removeArtifact(project: UUID, relativePath: String) throws {
        guard !relativePath.hasPrefix("/"), !relativePath.split(separator: "/").contains("..") else { throw GoatlingError.invalid("Invalid artifact path") }
        let url = paths.project(project).appendingPathComponent(relativePath)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
