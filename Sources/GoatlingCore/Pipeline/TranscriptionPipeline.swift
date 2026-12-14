import Foundation

public enum ClipStage: Sendable, Equatable {
    case noAudio, needsAnalysis, analyzed, transcribing(done: Int, total: Int), transcribed, llmDone, transcriptUnreadable
    public var title: String {
        switch self {
        case .noAudio: "No audio"; case .needsAnalysis: "Needs audio analysis"; case .analyzed: "Transcribe"
        case .transcribing(let done, let total): "Continue transcription (\(done) of \(total))"
        case .transcribed: "Transcribed"; case .llmDone: "Claude analyzed"; case .transcriptUnreadable: "Transcript unreadable"
        }
    }
}
public struct WhisperRequestKey: Codable, Sendable, Equatable {
    public var model: String
    public var language: String?
    public var promptVersion: Int
    public var chunkStart: Double
    public var chunkEnd: Double
    public var mediaQuickHash: String
}
struct CachedWhisper: Codable, Sendable {
    var schemaVersion = 1
    var key: WhisperRequestKey
    var chunks: [ChunkResponse]
}
public actor AsyncLimiter {
    public static let whisper = AsyncLimiter(limit: 3)
    public static let llm = AsyncLimiter(limit: 2)
    private let limit: Int
    private var active = 0
    public init(limit: Int) { self.limit = max(1, limit) }
    public func acquire() async throws {
        while active >= limit { try await Task.sleep(for: .milliseconds(25)) }
        try Task.checkCancellation(); active += 1
    }
    public func release() { active -= 1 }
}
public extension ClipPipeline {
    static func language(project: ProjectSettings, app: AppSettings) -> String? {
        switch project.language { case .useGlobal: app.transcriptionLanguage; case .auto: nil; case .code(let code): code }
    }
    func stage(clip: Clip, project: UUID, store: ProjectStore, language: String?) async -> ClipStage {
        guard clip.audio != nil, clip.duration >= 0.1 else { return .noAudio }
        do { if try await store.loadTranscript(project: project, clip: clip.id) != nil { return await store.hasLLMResult(project: project, clip: clip.id) ? .llmDone : .transcribed } }
        catch { return .transcriptUnreadable }
        guard let audio = try? await store.loadAudio(project: project, clip: clip) else { return .needsAnalysis }
        var done = 0
        for chunk in audio.analysis.chunks {
            let key = Self.key(clip, chunk, language)
            if let data = try? await store.readArtifact(project: project, relativePath: Self.chunkPath(clip.id, String(format: "%03d", chunk.index))),
               let cached = try? JSONCoding.decoder().decode(CachedWhisper.self, from: data), cached.key == key { done += 1 }
        }
        return done == 0 ? .analyzed : .transcribing(done: done, total: audio.analysis.chunks.count)
    }
    func transcribe(clip: Clip, project: UUID, store: ProjectStore, audio: AnalyzedAudio, language: String?, key: String,
                    client: WhisperClient = WhisperClient(), force: Bool = false,
                    writer: @escaping @Sendable (Clip, ChunkPlan, URL) async throws -> Void = { try await AudioChunkWriter().write(clip: $0, chunk: $1, to: $2) },
                    progress: @escaping ProgressSink = { _, _ in }) async throws -> ClipTranscript {
        if !force, let cached = try await store.loadTranscript(project: project, clip: clip.id) {
            await client.http.metrics.hit("transcript"); return cached
        }
        guard clip.audio != nil, clip.duration >= 0.1 else {
            let empty = ClipTranscript(clipID: clip.id, source: clip.media)
            try await store.saveTranscript(empty, project: project); return empty
        }
        let plans = audio.analysis.chunks
        let responses = try await withThrowingTaskGroup(of: [ChunkResponse].self) { group in
            var next = 0, completed = 0, output: [ChunkResponse] = []
            func enqueue(_ chunk: ChunkPlan) {
                group.addTask {
                    try await transcribeChunk(clip: clip, plan: chunk, name: String(format: "%03d", chunk.index), project: project, store: store, language: language, key: key, client: client, writer: writer, progress: progress)
                }
            }
            while next < min(3, plans.count) { enqueue(plans[next]); next += 1 }
            for try await response in group {
                output.append(contentsOf: response); completed += 1
                progress(Double(completed) / Double(max(1, plans.count)), "Transcribed \(completed) of \(plans.count) chunks")
                if next < plans.count { enqueue(plans[next]); next += 1 }
            }
            return output
        }
        try Task.checkCancellation()
        var params = TranscriptionParams(); params.language = language; params.model = "whisper-1"; params.promptVersion = WhisperClient.promptVersion
        let assembled = TranscriptAssembler.assemble(clip: clip, chunks: responses, runs: audio.analysis.runs, params: params)
        try await store.saveTranscript(assembled.transcript, project: project)
        await client.http.log?.info("Transcript assembled: \(assembled.transcript.words.count) words, \(assembled.hallucinationsDropped) silent-run words dropped, segments-only=\(assembled.segmentsOnly), punctuation fallbacks=\(assembled.punctuationFallbacks)")
        return assembled.transcript
    }
    private func transcribeChunk(clip: Clip, plan: ChunkPlan, name: String, project: UUID, store: ProjectStore, language: String?, key: String,
                                  client: WhisperClient, writer: @escaping @Sendable (Clip, ChunkPlan, URL) async throws -> Void,
                                  progress: @escaping ProgressSink) async throws -> [ChunkResponse] {
        let requestKey = Self.key(clip, plan, language), relative = Self.chunkPath(clip.id, name)
        if let data = try? await store.readArtifact(project: project, relativePath: relative),
           let cached = try? JSONCoding.decoder().decode(CachedWhisper.self, from: data), cached.schemaVersion == 1, cached.key == requestKey {
            await client.http.metrics.hit("whisper"); return cached.chunks
        }
        // Key changes require an explicit Re-transcribe action at the caller; cache identity
        // prevents silently reusing words from a different language/media/chunk boundary.
        let file = store.paths.project(project).appendingPathComponent("audio/\(clip.id)/chunk-\(name).m4a")
        try await AsyncLimiter.whisper.acquire()
        let responses: [ChunkResponse]
        do {
            try await writer(clip, plan, file)
            let response = try await client.transcribe(file: file, language: language, key: key, progress: progress)
            responses = [.init(start: plan.start, response: response)]
            await AsyncLimiter.whisper.release()
        } catch {
            await AsyncLimiter.whisper.release()
            if let failure = error as? HTTPFailure, failure.kind == .tooLarge, plan.end - plan.start > 0.2 {
                let mid = (plan.start + plan.end) / 2
                let left = try await transcribeChunk(clip: clip, plan: .init(index: plan.index, start: plan.start, end: mid), name: name + "a", project: project, store: store, language: language, key: key, client: client, writer: writer, progress: progress)
                let right = try await transcribeChunk(clip: clip, plan: .init(index: plan.index, start: mid, end: plan.end), name: name + "b", project: project, store: store, language: language, key: key, client: client, writer: writer, progress: progress)
                responses = left + right
            } else { throw error }
        }
        // Durable immediately: completed siblings survive failures and process interruption.
        try await store.writeArtifact(JSONCoding.encoder().encode(CachedWhisper(key: requestKey, chunks: responses)), project: project, relativePath: relative)
        return responses
    }
    private static func chunkPath(_ clip: UUID, _ name: String) -> String { "transcripts/\(clip)/chunk-\(name).json" }
    private static func key(_ clip: Clip, _ plan: ChunkPlan, _ language: String?) -> WhisperRequestKey {
        .init(model: "whisper-1", language: language, promptVersion: WhisperClient.promptVersion, chunkStart: plan.start, chunkEnd: plan.end, mediaQuickHash: clip.media.fingerprint.quickHash)
    }
}

public extension ClipPipeline {
    /// Explicit, offline repair of a legacy assembled transcript. Does not write,
    /// upload, read credentials or invalidate word-index decisions behind the caller.
    func assembleCached(clip: Clip, project: UUID, store: ProjectStore) async throws -> ClipTranscript {
        guard let previous = try await store.loadTranscript(project: project, clip: clip.id),
              let audio = try await store.loadAudio(project: project, clip: clip) else {
            throw GoatlingError.invalid("Cached transcript and audio analysis are required. Use Transcribe to continue missing work.")
        }
        var chunks: [ChunkResponse] = []
        for plan in audio.analysis.chunks {
            let data = try await store.readArtifact(project: project, relativePath: Self.chunkPath(clip.id, String(format: "%03d", plan.index)))
            let cached = try JSONCoding.decoder().decode(CachedWhisper.self, from: data)
            guard cached.key == Self.key(clip, plan, previous.params.language) else { throw GoatlingError.invalid("Cached chunk parameters differ. Use Re-transcribe explicitly.") }
            chunks += cached.chunks
        }
        guard !chunks.isEmpty else { throw GoatlingError.invalid("No raw chunks are cached. Use Transcribe explicitly.") }
        return TranscriptAssembler.assemble(clip: clip, chunks: chunks, runs: audio.analysis.runs, params: previous.params).transcript
    }
}
