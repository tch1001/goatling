import Foundation
import Testing
@testable import GoatlingCore

func messageReply(_ text: String, stop: String = "end_turn") throws -> String {
    String(data: try JSONSerialization.data(withJSONObject: ["stop_reason": stop, "content": [["type": "thinking"], ["type": "text", "text": text]]]), encoding: .utf8)!
}
@Test func anthropicContractHeadersBodyAndModelDefaults() throws {
    let request = try AnthropicClient.request(key: "fake-key", text: "0:hello")
    #expect(request.value(forHTTPHeaderField: "x-api-key") == "fake-key")
    #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    let body = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
    #expect(body["model"] as? String == "claude-haiku-5-5")
    #expect(body["max_tokens"] as? Int == 16000)
    #expect(body["temperature"] == nil && body["thinking"] == nil && body["fallbacks"] == nil)
    let output = try #require(body["output_config"] as? [String: Any])
    #expect((output["format"] as? [String: Any])?["type"] as? String == "json_schema")
    #expect(output["effort"] as? String == "medium")
    let messages = try #require(body["messages"] as? [[String: Any]])
    #expect(messages.count == 1 && messages[0]["role"] as? String == "user")
    for model in ["claude-sonnet-5-5", "claude-opus-5-5"] {
        let fallback = try AnthropicClient.request(model: model, key: "fake", text: "x")
        #expect(fallback.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect((try JSONSerialization.jsonObject(with: fallback.httpBody!) as? [String: Any])?["fallbacks"] as? String == "default")
    }
}
@Test func llmValidatesEachItemRejectsContextAndDemotesOverHalf() throws {
    let text = #"{"cuts":[{"start":10,"end":11,"kind":"filler","confidence":"high","reason":"valid"},{"start":9,"end":10,"kind":"filler","confidence":"high","reason":"context"},{"start":14,"end":13,"kind":"retake","confidence":"high","reason":"backwards"},{"start":12.5,"end":13,"kind":"tangent","confidence":"high","reason":"fraction"}]}"#
    let section = try LLMAnalyzer.validate(text, range: 10..<20)
    #expect(section.cuts.count == 1 && !section.demoted)
    let eager = try LLMAnalyzer.validate(#"{"cuts":[{"start":0,"end":6,"kind":"retake","confidence":"high","reason":"too much"}]}"#, range: 0..<10)
    #expect(eager.demoted)
    let fenced = try LLMAnalyzer.validate("```json\n" + text + "\n```", range: 10..<20)
    #expect(fenced == section)
    #expect(throws: GoatlingError.self) { try LLMAnalyzer.validate("not JSON", range: 0..<5) }
}
@Test func llmChunkBoundsAndContextAreExplicit() {
    let words = (0..<4300).map { Word(text: $0 % 10 == 9 ? "end." : "word", start: Double($0), end: Double($0) + 0.3) }
    let ranges = LLMAnalyzer.chunks(words: words, runs: [])
    #expect(ranges.allSatisfy { $0.count <= 2000 })
    #expect(ranges.first?.lowerBound == 0 && ranges.last?.upperBound == words.count)
    let text = LLMAnalyzer.message(words: words, range: 100..<110, states: [.word(102): .init(marks: [.init(source: .filler, cut: false, reason: "maybe")])])
    #expect(text.contains("CONTEXT 0:word"))
    #expect(text.contains("102:word*"))
    #expect(text.contains("CONTEXT 110:word"))
}
@Test func llmMaxTokensSplitsOnceAndSecondRunUsesCache() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let fixture = HTTPFixture([.init(body: try messageReply("", stop: "max_tokens")), .init(body: try messageReply(#"{"cuts":[{"start":0,"end":0,"kind":"filler","confidence":"high","reason":"first"}]}"#)), .init(body: try messageReply(#"{"cuts":[]}"#))])
    let analyzer = LLMAnalyzer(client: .init(http: fixture.client())), store = ProjectStore(paths: paths), clip = fixtureClip(), project = UUID()
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: testWords("one two. three four."))
    let first = try await analyzer.analyze(transcript: transcript, runs: [], edit: .init(), model: "claude-haiku-5-5", key: "fake", project: project, store: store)
    #expect(first.sections.count == 2 && fixture.count == 3 && first.cutCount == 1)
    let second = try await analyzer.analyze(transcript: transcript, runs: [], edit: .init(), model: "claude-haiku-5-5", key: "fake", project: project, store: store)
    #expect(first == second && fixture.count == 3)
}
@Test func malformedRetriesOnceThenWarnsWithoutChangingLocalMarks() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let fixture = HTTPFixture([.init(body: try messageReply("bad")), .init(body: try messageReply("bad again"))])
    let clip = fixtureClip(), transcript = ClipTranscript(clipID: UUID(), source: fixtureClip().media, words: testWords("one two"))
    let existing = EditState(tokens: [clip.id: [.word(0): .init(marks: [.init(source: .filler, cut: true, reason: "um")], manual: .keep)]])
    let result = try await LLMAnalyzer(client: .init(http: fixture.client())).analyze(transcript: transcript, runs: [], edit: existing, model: "custom", key: "fake", project: UUID(), store: ProjectStore(paths: paths))
    #expect(fixture.count == 2 && result.warnings.count == 1 && result.sections.isEmpty)
    #expect(result.applying(to: existing, clip: clip.id) == existing)
}
@Test func structuredFormat400FallsBackOnlyOnce() async throws {
    let f = HTTPFixture([.init(status: 400, body: #"{"error":{"type":"invalid_request_error","message":"format unsupported"}}"#), .init(body: try messageReply(#"{"cuts":[]}"#))])
    _ = try await AnthropicClient(http: f.client()).analyze(model: "custom", key: "fake", text: "0:hello", allowFormatFallback: true)
    #expect(f.count == 2)
    let bodies = f.state.withLock { $0.bodies }
    let body = try #require(JSONSerialization.jsonObject(with: bodies[1]) as? [String: Any])
    #expect((body["output_config"] as? [String: Any])?["format"] == nil)
}

@Test func refusalAndRepeatedTruncationRemainNonFatal() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let clip = fixtureClip(), transcript = ClipTranscript(clipID: UUID(), source: fixtureClip().media, words: testWords("one two. three four."))
    let refused = HTTPFixture([.init(body: try messageReply("", stop: "refusal"))])
    let result = try await LLMAnalyzer(client: .init(http: refused.client())).analyze(transcript: transcript, runs: [], edit: .init(), model: "custom", key: "fake", project: clip.id, store: ProjectStore(paths: paths))
    #expect(result.sections.isEmpty && result.warnings.count == 1 && refused.count == 1)
    let truncated = HTTPFixture([.init(body: try messageReply("", stop: "max_tokens")), .init(body: try messageReply("", stop: "max_tokens")), .init(body: try messageReply("", stop: "max_tokens"))])
    let capped = try await LLMAnalyzer(client: .init(http: truncated.client())).analyze(transcript: transcript, runs: [], edit: .init(), model: "other", key: "fake", project: clip.id, store: ProjectStore(paths: paths))
    #expect(capped.sections.isEmpty && capped.warnings.count == 2 && truncated.count == 3)
}

@Test func correctedWordsChangeFutureLLMContextAndCacheIdentity() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let fixture = HTTPFixture([.init(body: try messageReply(#"{"cuts":[]}"#)), .init(body: try messageReply(#"{"cuts":[]}"#))])
    let analyzer = LLMAnalyzer(client: .init(http: fixture.client())), store = ProjectStore(paths: paths), clip = fixtureClip(), project = UUID()
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: testWords("original word"))
    _ = try await analyzer.analyze(transcript: transcript, runs: [], edit: .init(), model: "claude-haiku-5-5", key: "fake", project: project, store: store)
    var edit = EditState(); edit.setText("corrected phrase", clip: clip.id, word: 0)
    _ = try await analyzer.analyze(transcript: transcript, runs: [], edit: edit, model: "claude-haiku-5-5", key: "fake", project: project, store: store)
    #expect(fixture.count == 2)
    _ = try await analyzer.analyze(transcript: transcript, runs: [], edit: edit, model: "claude-haiku-5-5", key: "fake", project: project, store: store)
    #expect(fixture.count == 2)
    #expect(transcript.words.first?.text == "original")
}
