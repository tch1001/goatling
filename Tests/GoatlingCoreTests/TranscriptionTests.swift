import Foundation
import Testing
@testable import GoatlingCore

@Test func keyStoreUsesOnlyFakeDirectoryAndRestrictiveModes() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let dir = paths.root.appendingPathComponent("fake-keys"), store = KeyStore(directory: paths.root.appendingPathComponent("fake-keys"))
    try await store.write("  fixture-secret\n", for: .openai)
    #expect(try await store.read(.openai) == "fixture-secret")
    #expect((try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    #expect((try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("openai").path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    try await store.clear(.openai); #expect(await !store.isSet(.openai))
}
@Test func whisperMultipartHasContractFieldsAndLanguageUnlessAuto() throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let file = paths.root.appendingPathComponent("audio.m4a"); try Data("fixture audio".utf8).write(to: file)
    for language: String? in ["en", "fr", nil] {
        let body = try MultipartFile(fields: WhisperClient.fields(language: language), file: file, directory: paths.root); defer { body.remove() }
        let text = try String(contentsOf: body.url, encoding: .utf8)
        #expect(text.contains("name=\"model\"\r\n\r\nwhisper-1"))
        #expect(text.contains("name=\"timestamp_granularities[]\"\r\n\r\nword"))
        #expect(text.contains("name=\"timestamp_granularities[]\"\r\n\r\nsegment"))
        #expect(text.contains("name=\"response_format\"\r\n\r\nverbose_json"))
        #expect(text.contains("name=\"language\"") == (language != nil))
        if let language { #expect(text.contains("name=\"language\"\r\n\r\n\(language)")) }
    }
}
@Test func httpRetriesServerAndRateLimitsButNeverAuthOrQuota() async throws {
    let request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
    let fixture = HTTPFixture([.init(status: 503, body: "{}"), .init(status: 429, body: "{}", headers: ["retry-after": "0"]), .init(body: "ok")])
    #expect(try await fixture.client().send(request) == Data("ok".utf8)); #expect(fixture.count == 3)
    for status in [401, 403, 429] {
        let f = HTTPFixture([.init(status: status, body: "{\"error\":{\"code\":\"insufficient_quota\"}}")])
        await #expect(throws: HTTPFailure.self) { _ = try await f.client().send(request) }
        #expect(f.count == 1)
    }
}
@Test func invalidKeyRejectsQueuedRequestsWithoutRetryStorm() async throws {
    let f = HTTPFixture([.init(status: 401, body: "{}")]), request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
    let client = f.client()
    for _ in 0..<3 { await #expect(throws: HTTPFailure.self) { _ = try await client.send(request) } }
    #expect(f.count == 1)
}
@Test func assemblyOffsetsOverlapHallucinationsPunctuationAndFallback() throws {
    let clip = fixtureClip(duration: 20)
    let response = try JSONDecoder().decode(WhisperResponse.self, from: Data(#"{"language":"english","words":[{"word":"hello","start":0,"end":1.5},{"word":"world","start":1,"end":2},{"word":"ghost","start":5,"end":5.5}],"segments":[{"start":0,"end":2,"text":"Hello, world!"}]}"#.utf8))
    let result = TranscriptAssembler.assemble(clip: clip, chunks: [.init(start: 2, response: response)], runs: [.init(start: 6, end: 20)], params: .init())
    #expect(result.transcript.words.map(\.text) == ["Hello,", "world!"])
    #expect(result.transcript.words[0].start == 2 && result.transcript.words[0].end == 3)
    #expect(result.hallucinationsDropped == 1)
    let segmentOnly = try JSONDecoder().decode(WhisperResponse.self, from: Data(#"{"segments":[{"start":0,"end":2,"text":"One two."}]}"#.utf8))
    let fallback = TranscriptAssembler.assemble(clip: clip, chunks: [.init(start: 0, response: segmentOnly)], runs: [], params: .init())
    #expect(fallback.segmentsOnly && fallback.transcript.words.count == 2)
    #expect(fallback.transcript.words[1].start == 1)
    var mismatch = response; mismatch.segments?[0].text = "Different words!"
    let raw = TranscriptAssembler.assemble(clip: clip, chunks: [.init(start: 0, response: mismatch)], runs: [], params: .init())
    #expect(raw.transcript.words[0].text == "hello" && raw.punctuationFallbacks == 1)
}
@Test func transcriptionResumesChunksAndReusesCompletedTranscript() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let store = ProjectStore(paths: paths), project = UUID(), clip = fixtureClip(duration: 4)
    let audio = AnalyzedAudio(analysis: .init(frameCount: 0, noiseFloorDB: -40, thresholdDB: -30, runs: [], chunks: [.init(index: 0, start: 0, end: 2), .init(index: 1, start: 2, end: 4)], sourceHash: clip.media.fingerprint.quickHash), envelope: [])
    let f = HTTPFixture([.init(body: #"{"words":[{"word":"one","start":0,"end":0.5}]}"#), .init(body: #"{"words":[{"word":"two","start":0,"end":0.5}]}"#)])
    let client = WhisperClient(http: f.client())
    let writer: @Sendable (Clip, ChunkPlan, URL) async throws -> Void = { _, _, url in
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fake-aac".utf8).write(to: url)
    }
    let pipeline = ClipPipeline()
    let first = try await pipeline.transcribe(clip: clip, project: project, store: store, audio: audio, language: "en", key: "fake", client: client, writer: writer)
    #expect(first.words.count == 2 && f.count == 2)
    try await store.removeArtifact(project: project, relativePath: "transcripts/\(clip.id)/transcript.json")
    let resumed = try await pipeline.transcribe(clip: clip, project: project, store: store, audio: audio, language: "en", key: "fake", client: client, writer: writer)
    #expect(resumed == first && f.count == 2)
    _ = try await pipeline.transcribe(clip: clip, project: project, store: store, audio: audio, language: "fr", key: "fake", client: client, writer: writer)
    #expect(f.count == 2) // Language change does not silently bill again.
}
@Test func settingsAutoSurvivesEncodeDecode() throws {
    var settings = AppSettings(); settings.transcriptionLanguage = nil
    let decoded = try JSONCoding.decoder().decode(AppSettings.self, from: JSONCoding.encoder().encode(settings))
    #expect(decoded.transcriptionLanguage == nil)
}

@Test func partialChunkCacheUploadsOnlyTheMissingChunk() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let store = ProjectStore(paths: paths), clip = fixtureClip(duration: 4), project = UUID()
    let audio = AnalyzedAudio(analysis: .init(frameCount: 0, noiseFloorDB: -40, thresholdDB: -30, runs: [], chunks: [.init(index: 0, start: 0, end: 2), .init(index: 1, start: 2, end: 4)], sourceHash: clip.media.fingerprint.quickHash), envelope: [])
    try await store.saveAudio(audio, project: project, clip: clip.id)
    let response = try JSONDecoder().decode(WhisperResponse.self, from: Data(#"{"words":[{"word":"cached","start":0,"end":0.5}]}"#.utf8))
    let cached = CachedWhisper(key: .init(model: "whisper-1", language: "en", promptVersion: 1, chunkStart: 0, chunkEnd: 2, mediaQuickHash: clip.media.fingerprint.quickHash), chunks: [.init(start: 0, response: response)])
    try await store.writeArtifact(JSONCoding.encoder().encode(cached), project: project, relativePath: "transcripts/\(clip.id)/chunk-000.json")
    #expect(await ClipPipeline().stage(clip: clip, project: project, store: store, language: "en") == .transcribing(done: 1, total: 2))
    let fixture = HTTPFixture([.init(body: #"{"words":[{"word":"new","start":0,"end":0.5}]}"#)])
    let transcript = try await ClipPipeline().transcribe(clip: clip, project: project, store: store, audio: audio, language: "en", key: "fake", client: .init(http: fixture.client()), writer: { _, plan, url in
        #expect(plan.index == 1)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fake".utf8).write(to: url)
    })
    #expect(fixture.count == 1 && transcript.words.map(\.text) == ["cached", "new"])
    #expect(transcript.words[1].start == 2)
}
@Test func oversizedWhisperChunkSplitsAndCachesBothChildren() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let clip = fixtureClip(duration: 4), store = ProjectStore(paths: paths), project = UUID()
    let audio = AnalyzedAudio(analysis: .init(frameCount: 0, noiseFloorDB: -40, thresholdDB: -30, runs: [], chunks: [.init(index: 0, start: 0, end: 4)]), envelope: [])
    let fixture = HTTPFixture([.init(status: 413, body: "{}"), .init(body: #"{"words":[{"word":"left","start":0,"end":0.5}]}"#), .init(body: #"{"words":[{"word":"right","start":0,"end":0.5}]}"#)])
    let transcript = try await ClipPipeline().transcribe(clip: clip, project: project, store: store, audio: audio, language: "en", key: "fake", client: .init(http: fixture.client()), writer: { _, _, url in
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fake".utf8).write(to: url)
    })
    #expect(fixture.count == 3 && transcript.words.count == 2 && transcript.words[1].start == 2)
    #expect(try await store.readArtifact(project: project, relativePath: "transcripts/\(clip.id)/chunk-000a.json").count > 0)
}

@Test func tiedWhisperTimesAndInteriorSilenceNeverLoseRealWords() throws {
    let clip = fixtureClip(duration: 15)
    let texts = ["It", "plays", "a", "huge", "role", "in", "a", "lot", "of", "industries."]
    let raw = texts.enumerated().map { i, text in WhisperResponse.Entry(word: text, start: i < 5 ? Double(i) * 0.1 : 2, end: i < 5 ? Double(i + 1) * 0.1 : 2) }
    let response = WhisperResponse(words: raw)
    let result = TranscriptAssembler.assemble(clip: clip, chunks: [.init(start: 0, response: response)], runs: [.init(start: 1, end: 5)], params: .init())
    #expect(result.transcript.words.map(\.text) == texts)
    #expect(result.transcript.words.allSatisfy { $0.end > $0.start })
    #expect(result.transcript.assembly?.inputWords == 10)
    #expect(result.transcript.assembly?.removedWords == 0)
}
@Test func overlapDuplicatesAreAuditedButSameChunkRepetitionsSurvive() throws {
    let response = try JSONDecoder().decode(WhisperResponse.self, from: Data(#"{"words":[{"word":"the","start":1,"end":1.2},{"word":"the","start":1.2,"end":1.4}]}"#.utf8))
    let result = TranscriptAssembler.assemble(clip: fixtureClip(), chunks: [.init(start: 0, response: response), .init(start: 0, response: response)], runs: [], params: .init())
    #expect(result.transcript.words.count == 2)
    #expect(result.transcript.assembly?.overlapDuplicatesRemoved == 2)
    #expect(result.transcript.assembly!.inputWords - result.transcript.assembly!.removedWords == result.transcript.words.count)
}

@Test func supportedQuietTailIsKeptAndHighNoSpeechTailIsAudited() throws {
    let raw = #"{"words":[{"word":"quiet","start":8,"end":8.4},{"word":"ghost","start":9,"end":9.4}],"segments":[{"start":8,"end":8.5,"text":"quiet","no_speech_prob":0.1},{"start":9,"end":9.5,"text":"ghost","no_speech_prob":0.98}]}"#
    let response = try JSONDecoder().decode(WhisperResponse.self, from: Data(raw.utf8))
    let result = TranscriptAssembler.assemble(clip: fixtureClip(duration: 10), chunks: [.init(start: 0, response: response)], runs: [.init(start: 7, end: 10)], params: .init()).transcript
    #expect(result.words.map(\.text) == ["quiet"])
    #expect(result.assembly?.hallucinatedTailRemoved == 1)
    let json = try #require(JSONSerialization.jsonObject(with: JSONCoding.encoder().encode(result)) as? [String: Any])
    #expect((json["assembly"] as? [String: Any])?["removedWords"] as? Int == 1)
}

@Test func legacyCachedTranscriptCanBeReassembledOfflineWithoutWritingOldDecisions() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let store = ProjectStore(paths: paths), clip = fixtureClip(duration: 5), id = UUID()
    let audio = AnalyzedAudio(analysis: .init(frameCount: 0, noiseFloorDB: -50, thresholdDB: -40, runs: [], chunks: [.init(index: 0, start: 0, end: 5)], sourceHash: clip.media.fingerprint.quickHash), envelope: [])
    try await store.saveAudio(audio, project: id, clip: clip.id)
    let previous = ClipTranscript(clipID: clip.id, source: clip.media, words: [.init(text: "role", start: 1, end: 2)])
    try await store.saveTranscript(previous, project: id)
    let raw = try JSONDecoder().decode(WhisperResponse.self, from: Data(#"{"words":[{"word":"huge","start":1,"end":1},{"word":"role","start":1,"end":2}]}"#.utf8))
    let cache = CachedWhisper(key: .init(model: "whisper-1", language: previous.params.language, promptVersion: 1, chunkStart: 0, chunkEnd: 5, mediaQuickHash: clip.media.fingerprint.quickHash), chunks: [.init(start: 0, response: raw)])
    try await store.writeArtifact(JSONCoding.encoder().encode(cache), project: id, relativePath: "transcripts/\(clip.id)/chunk-000.json")
    let repaired = try await ClipPipeline().assembleCached(clip: clip, project: id, store: store)
    #expect(repaired.words.map(\.text) == ["huge", "role"])
    #expect(repaired.assembly?.removedWords == 0)
    #expect(try await store.loadTranscript(project: id, clip: clip.id) == previous)
}
