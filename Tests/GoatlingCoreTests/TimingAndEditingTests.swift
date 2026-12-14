import Foundation
import Testing
@testable import GoatlingCore

private func timingAudio(_ voiced: [TimeSpan], duration: Double = 2) -> AnalyzedAudio {
    let envelope = (0..<Int(duration * 100)).map { i -> UInt8 in voiced.contains { Double(i) / 100 >= $0.start && Double(i) / 100 < $0.end } ? 85 : 15 }
    return AudioAnalyzer.summarize(envelope: envelope, duration: duration, threshold: -40, sourceHash: "fixture")
}
@Test func speechAlignmentFixesShiftedBWithoutDuplicatingC() {
    let clip = fixtureClip(duration: 2, fps: 100)
    let raw = [Word(text: "A", start: 0, end: 0.3), .init(text: "B", start: 0.9, end: 1.2), .init(text: "C", start: 1.2, end: 1.5), .init(text: "D.", start: 1.5, end: 1.9)]
    let spoken = [Word(text: "a", start: 0, end: 0.3), .init(text: "b", start: 0.3, end: 0.8), .init(text: "c", start: 0.8, end: 1.2), .init(text: "d", start: 1.2, end: 1.6)]
    let audio = timingAudio([.init(0, 1.6)]), transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: raw)
    let alignment = TimingRefiner.refine(transcript: transcript, recognized: spoken, audio: audio, duration: 2)
    let edit = EditState(tokens: [clip.id: [.word(1): .init(manual: .cut)]])
    let effective = TimingRefiner.effective(transcript, alignment: alignment, audio: audio, edit: edit, duration: 2)
    #expect(effective.words.map(\.text) == raw.map(\.text))
    let keep = CutPlanner.keepRanges(clip: clip, words: effective.words, audio: audio, edit: edit, settings: .init())
    #expect(keep == [.init(0, 0.3), .init(0.8, 2)])
    #expect(keep.filter { $0.start <= 0.8 && $0.end > 0.8 }.count == 1)
    #expect(alignment.quality.movedOver100MS == 3 && alignment.quality.alignedWords == 4)
}
@Test func collapsedRunSpreadsAcrossVoicedEnvelopeBetweenAnchors() {
    let clip = fixtureClip(duration: 2, fps: 100)
    let raw = [Word(text: "A", start: 0, end: 0.3), .init(text: "B", start: 0.5, end: 0.51), .init(text: "C", start: 0.51, end: 0.52), .init(text: "D", start: 0.9, end: 1.2)]
    let audio = timingAudio([.init(0, 0.8), .init(0.9, 1.2)]), transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: raw)
    let result = TimingRefiner.refine(transcript: transcript, recognized: [], audio: audio, duration: 2)
    #expect(result.quality.collapsedBefore == 2 && result.quality.collapsedAfter == 0)
    #expect(result.timings[1] == .init(0.3, 0.55)); #expect(result.timings[2] == .init(0.55, 0.8))
    let edit = EditState(tokens: [clip.id: [.word(1): .init(manual: .cut)]])
    let words = TimingRefiner.effective(transcript, alignment: result, audio: audio, edit: edit, duration: 2).words
    let keep = CutPlanner.keepRanges(clip: clip, words: words, audio: audio, edit: edit, settings: .init())
    #expect(keep[0].end == 0.3 && keep[1].start == 0.55)
}
@Test func stretchedWordShedsTrailingSilenceAndUnmatchedWordsUseEnergyAnchors() {
    let clip = fixtureClip(duration: 3)
    let words = [Word(text: "in...", start: 0, end: 1.6), .init(text: "the", start: 1.6, end: 1.61), .init(text: "driver", start: 1.61, end: 1.62), .init(text: "done", start: 2.5, end: 3)]
    let audio = timingAudio([.init(0, 0.35), .init(0.8, 1.4), .init(2.5, 3)], duration: 3)
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: words)
    let speech = [Word(text: "in", start: 0, end: 0.35), .init(text: "done", start: 2.5, end: 3)]
    let result = TimingRefiner.refine(transcript: transcript, recognized: speech, audio: audio, duration: 3)
    #expect(result.quality.alignedWords == 2)
    #expect(result.timings[0].end == 0.35)
    #expect(result.timings[1].start >= 0.8 && result.timings[2].end <= 1.4 + 1e-9)
}
@Test func edgeSnappingSearches150MSButNeverEntersKeptRange() {
    let c = fixtureClip(duration: 3, fps: 100)
    let words = [Word(text: "A", start: 0, end: 0.8), .init(text: "B", start: 1, end: 1.4), .init(text: "C", start: 1.6, end: 2)]
    var audio = timingAudio([.init(0, 3)], duration: 3); audio.envelope[88] = 0; audio.envelope[152] = 0
    let edit = EditState(tokens: [c.id: [.word(1): .init(manual: .cut)]])
    let keep = CutPlanner.keepRanges(clip: c, words: words, audio: audio, edit: edit, settings: .init())
    #expect(abs(keep[0].end - 0.88) < 1e-9 && abs(keep[1].start - 1.52) < 1e-9)
}
@Test func manualSharedBoundaryAndLoneEdgePersistWithoutChangingTranscript() throws {
    let words = testWords("A B C", step: 0.5)
    var adjacent = words; adjacent[0].end = adjacent[1].start
    let shared = ManualTiming.trim(words: adjacent, overrides: [:], word: 1, leading: true, to: 0.6, duration: 2)
    #expect(shared[0]?.end == 0.6 && shared[1]?.start == 0.6)
    let lone = ManualTiming.trim(words: words, overrides: [:], word: 1, leading: false, to: 0.95, duration: 2)
    #expect(lone.count == 1 && lone[1]?.end == 0.95)
    var edit = EditState(); let id = UUID(); edit.wordTimings[id] = shared
    let decoded = try JSONCoding.decoder().decode(EditState.self, from: JSONCoding.encoder().encode(edit))
    #expect(decoded == edit)
    var undo = UndoStack<EditState>(); undo.push(.init(), label: "Trim")
    #expect(undo.undo(current: edit)?.wordTimings.isEmpty == true)
    #expect(undo.redo(current: .init()) == edit)
}
@Test func layoutOnlyWhitespaceAnchorsSurviveRoundtripAndSelectionIncludesPauses() throws {
    var layout = ScriptLayout(); try layout.set("\n\n", word: 2, offset: 0); try layout.set(" ", word: 1, offset: 2)
    #expect(throws: GoatlingError.self) { try layout.set("replacement", word: 0, offset: 0) }
    let clip = fixtureClip(), words = [Word(text: "Alpha", start: 0, end: 1), .init(text: "Beta", start: 2, end: 3)]
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: words), audio = timingAudio([.init(0, 1), .init(2, 3)], duration: 4)
    let selected: Set<TokenReference> = [.init(clip.id, .word(0)), .init(clip.id, .word(1))]
    let expanded = EditorSelection.includingPauses(selected, transcripts: [clip.id: transcript], audio: [clip.id: audio])
    #expect(expanded.contains(.init(clip.id, .gap(0))))
    var edit = EditState(); edit.layouts[clip.id] = layout
    #expect(try JSONCoding.decoder().decode(EditState.self, from: JSONCoding.encoder().encode(edit)) == edit)
}
@Test func migrationPreserves211ManualOverridesAndBacksUpV1BeforeSave() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    var project = ProjectManifest(clips: [fixtureClip()]); let id = project.clips[0].id
    for i in 0..<211 { project.edit.tokens[id, default: [:]][.word(i)] = .init(marks: [.init(source: .llm, cut: true, reason: "fixture")], manual: i % 2 == 0 ? .keep : .cut) }
    var old = try #require(JSONSerialization.jsonObject(with: JSONCoding.encoder().encode(project)) as? [String: Any]); old["schemaVersion"] = 1
    var edit = old["edit"] as! [String: Any]; edit["wordTimings"] = nil; edit["layouts"] = nil; old["edit"] = edit
    let bytes = try JSONSerialization.data(withJSONObject: old, options: [.sortedKeys])
    let url = paths.project(project.id).appendingPathComponent("project.json"); try AtomicFile.write(bytes, to: url)
    let store = ProjectStore(paths: paths), migrated = try await store.inspect(project.id)
    #expect(migrated.schemaVersion == 2 && migrated.edit.tokens == project.edit.tokens)
    #expect(migrated.edit.wordTimings.isEmpty && migrated.edit.layouts.isEmpty)
    #expect(try Data(contentsOf: url) == bytes)
    try await store.save(migrated)
    #expect(try Data(contentsOf: paths.project(project.id).appendingPathComponent("project.v1.json")) == bytes)
    #expect(try await store.inspect(project.id).edit.tokens == project.edit.tokens)
}
@Test func actualUserCopyMigrationIsReadOnlyAndKeepsAllManualTokens() throws {
    let path = URL(fileURLWithPath: "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library/Projects/0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5/project.json")
    guard FileManager.default.fileExists(atPath: path.path) else { return }
    let data = try Data(contentsOf: path), before = try JSONCoding.decoder().decode(ProjectManifest.self, from: data)
    let after = try JSONCoding.decoder().decode(ProjectManifest.self, from: ProjectMigrations.migrate(data))
    #expect(after.edit.tokens == before.edit.tokens)
    #expect(after.edit.tokens.values.flatMap(\.values).filter { $0.manual != nil }.count >= 211)
    let backup = path.deletingLastPathComponent().appendingPathComponent("project.v1.json")
    if FileManager.default.fileExists(atPath: backup.path) {
        let v1 = try JSONCoding.decoder().decode(ProjectManifest.self, from: Data(contentsOf: backup))
        for (clip, tokens) in v1.edit.tokens {
            for (token, state) in tokens where state.manual != nil {
                // Later edits may change the manual choice; the identity must survive.
                #expect(after.edit.tokens[clip]?[token] != nil)
            }
        }
    }
    #expect(try Data(contentsOf: path) == data)
}

@Test func collapsedRunAuditCountsRunsSeparatelyAndCacheKeyTracksAudio() {
    let clip = fixtureClip(duration: 4)
    let raw = [Word(text: "A", start: 0.5, end: 0.51), .init(text: "B", start: 0.51, end: 0.52), .init(text: "C", start: 2, end: 2.5), .init(text: "D", start: 3, end: 3.01)]
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: raw)
    let audio = timingAudio([.init(0, 1.5), .init(2, 2.5), .init(3, 4)], duration: 4)
    let result = TimingRefiner.refine(transcript: transcript, recognized: [], audio: audio, duration: 4)
    #expect(result.quality.collapsedBefore == 3 && result.quality.collapsedRunsBefore == 2)
    #expect(result.quality.collapsedRunsAfter == 0)
    var changed = audio; changed.envelope[0] = 0
    #expect(TimingRefiner.key(transcript: transcript, audio: changed) != result.key)
    changed = audio; changed.analysis.sourceHash = "new audio"
    #expect(TimingRefiner.key(transcript: transcript, audio: changed) != result.key)
}
@Test func overlappedASRAnchorsAndFrameRoundingNeverCutKeptWord() {
    let clip = fixtureClip(duration: 3, fps: 30)
    let raw = testWords("A B C D", step: 0.5)
    let spoken = [Word(text: "A", start: 0, end: 0.45), .init(text: "B", start: 0.4, end: 0.92), .init(text: "C", start: 0.9, end: 1.5), .init(text: "D", start: 1.5, end: 2)]
    let audio = timingAudio([.init(0, 2)], duration: 3), transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: raw)
    let timing = TimingRefiner.refine(transcript: transcript, recognized: spoken, audio: audio, duration: 3)
    let edit = EditState(tokens: [clip.id: [.word(1): .init(manual: .cut)]])
    let words = TimingRefiner.effective(transcript, alignment: timing, audio: audio, edit: edit, duration: 3).words
    #expect(zip(words, words.dropFirst()).allSatisfy { $0.end <= $1.start })
    let keep = CutPlanner.keepRanges(clip: clip, words: words, audio: audio, edit: edit, settings: .init())
    #expect(keep.count == 2)
    #expect(keep[0].end <= words[2].start && keep[1].start <= words[2].start)
    #expect(keep[1].end >= words[2].end && keep[0].end >= words[0].end)
    #expect(keep[0].end <= keep[1].start)
}
@Test func manualTimingsOverrideAlignmentAndDriveCutPlanAndSubtitles() {
    let clip = fixtureClip(duration: 3, fps: 100)
    let words = [Word(text: "A", start: 0, end: 0.5), .init(text: "B", start: 0.5, end: 1), .init(text: "C", start: 1, end: 1.5)]
    let raw = ClipTranscript(clipID: clip.id, source: clip.media, words: words), audio = timingAudio([.init(0, 1.5)], duration: 3)
    let timing = TimingRefiner.refine(transcript: raw, recognized: words, audio: audio, duration: 3)
    var project = ProjectManifest(clips: [clip]); project.edit.tokens[clip.id] = [.word(1): .init(manual: .cut)]
    project.edit.wordTimings[clip.id] = [1: .init(0.5, 0.8), 2: .init(0.8, 1.5)]
    let resolved = TimingRefiner.effective(raw, alignment: timing, audio: audio, edit: project.edit, duration: 3)
    let keeps = CutPlanner.plan(project, audio: [clip.id: audio], transcripts: [clip.id: resolved])
    #expect(keeps == [[.init(0, 0.5), .init(0.8, 3)]])
    let map = TimelineMap(durations: [3], keepRanges: keeps)
    let cues = SRTWriter.cues(project: project, transcripts: [clip.id: resolved], map: map)
    #expect(cues.map(\.text).joined(separator: " ") == "A C")
    #expect(raw.words == words)
}
@Test func scriptLayoutResetUndoAndWhitespaceDeletionPreserveDecisions() throws {
    let clip = fixtureClip(); let words = [Word(text: "First.", start: 0, end: 1), .init(text: "Second", start: 3, end: 4)]
    var edit = EditState(tokens: [clip.id: [.word(1): .init(manual: .cut)]])
    let initial = edit
    var layout = ScriptLayout(); #expect(layout.separator(before: 1, words: words) == "\n\n")
    try layout.set("", word: 1, offset: 0) // Backspace merges the default paragraph.
    try layout.set("\n", word: 0, offset: 3) // Formatting within a word keeps its identity.
    #expect(layout.separator(before: 1, words: words).isEmpty)
    edit.layouts[clip.id] = layout
    var undo = UndoStack<EditState>(); undo.push(initial, label: "Layout")
    let formatted = edit; edit.layouts = [:]; undo.push(formatted, label: "Reset layout")
    #expect(undo.undo(current: edit) == formatted)
    #expect(formatted.tokens == initial.tokens && formatted.wordTimings.isEmpty)
    #expect(try JSONCoding.decoder().decode(EditState.self, from: JSONCoding.encoder().encode(formatted)) == formatted)
}
@Test func waveformRangeAndHiddenPausesShareOneSelection() {
    let clip = fixtureClip(), words = [Word(text: "A", start: 0, end: 1), .init(text: "B", start: 2, end: 3)]
    let audio = timingAudio([.init(0, 1), .init(2, 3)], duration: 3)
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: words)
    let waveform = EditorSelection.overlapping(clip: clip.id, range: .init(0.5, 2.5), words: words, runs: audio.analysis.runs)
    let text: Set<TokenReference> = [.init(clip.id, .word(0)), .init(clip.id, .word(1))]
    #expect(EditorSelection.includingPauses(text, transcripts: [clip.id: transcript], audio: [clip.id: audio]) == waveform)
}
@Test func timingCacheRoundtripAndStaleAudioInvalidation() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let clip = fixtureClip(duration: 2), project = ProjectManifest(clips: [clip]), store = ProjectStore(paths: paths)
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: testWords("A B")), audio = timingAudio([.init(0, 2)])
    let result = TimingRefiner.refine(transcript: transcript, recognized: transcript.words, audio: audio, duration: 2)
    try await store.writeArtifact(JSONCoding.encoder().encode(result), project: project.id, relativePath: "audio/\(clip.id)/timing.json")
    #expect(try await store.loadTiming(project: project.id, transcript: transcript, audio: audio) == result)
    var changed = audio; changed.envelope[0] = 10
    #expect(try await store.loadTiming(project: project.id, transcript: transcript, audio: changed) == nil)
}
