import Foundation
import Testing
@testable import GoatlingCore
func testWords(_ text: String, start: Double = 0, step: Double = 0.3) -> [Word] {
    text.split(separator: " ").enumerated().map { .init(text: String($0.element), start: start + Double($0.offset) * step, end: start + Double($0.offset) * step + step * 0.8) }
}
@Test func contextualFillersPreserveRealWordsAndMatchLongestPhrase() {
    let settings = CleanupSettings()
    let real = FillerDetector.marks(words: testWords("I like it so much."), runs: [], settings: settings)
    #expect(real[.word(1)]?.cut == false && real[.word(3)]?.cut == false)
    let isolated = FillerDetector.marks(words: testWords("I, like, know it."), runs: [], settings: settings)
    #expect(isolated[.word(1)]?.cut == true)
    let multi = FillerDetector.marks(words: testWords("Yes, you know, it works."), runs: [], settings: settings)
    #expect(multi[.word(1)]?.cut == true && multi[.word(2)]?.cut == true)
    #expect(multi[.word(1)]?.reason == "you know")
}
@Test func alwaysFillersAndNeverFillerOverride() {
    var settings = CleanupSettings()
    #expect(FillerDetector.always("ummmm", settings: settings))
    settings.neverFillers = ["ummmm"]
    #expect(!FillerDetector.always("ummmm", settings: settings))
}
@Test func stuttersAndAllowedSingleRepeats() {
    let repeated = RetakeDetector.detect(words: testWords("I think I think it works"), runs: [], settings: .init())
    #expect(repeated.marks[.word(0)]?.cut == true && repeated.marks[.word(1)]?.cut == true)
    let allowed = RetakeDetector.detect(words: testWords("that that works"), runs: [], settings: .init())
    #expect(allowed.marks[.word(0)]?.cut != true)
}
@Test func falseStartButNotAnaphora() {
    let words = testWords("So the thing is") + testWords("So the thing about X is good.", start: 2)
    let detected = RetakeDetector.detect(words: words, runs: [.init(start: 1.15, end: 1.9)], settings: .init())
    #expect((0..<4).allSatisfy { detected.marks[.word($0)]?.cut == true })
    let different = RetakeDetector.detect(words: testWords("We need to build X. We need to test Y."), runs: [], settings: .init())
    #expect(!different.marks.values.contains { $0.cut })
}
@Test func threeTakesKeepLastAndGroupCapDemotes() {
    let words = testWords("The compiler makes this safe. The compiler makes this safe. The compiler makes this safe.")
    let detected = RetakeDetector.detect(words: words, runs: [], settings: .init())
    #expect(detected.groups.count == 1)
    #expect((0..<10).allSatisfy { detected.marks[.word($0)]?.cut == true })
    #expect((10..<15).allSatisfy { detected.marks[.word($0)]?.cut != true })
    let slow = testWords("The compiler makes this safe. The compiler makes this safe. The compiler makes this safe.", step: 6)
    let capped = RetakeDetector.detect(words: slow, runs: [], settings: .init())
    #expect(capped.groups.count == 1 && !capped.marks.values.contains { $0.cut })
}
@Test func localRunnerPreservesManualAndLLM() {
    let clip = fixtureClip(), word = TokenID.word(0)
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: testWords("um this works"))
    let existing = EditState(tokens: [clip.id: [word: .init(marks: [.init(source: .llm, cut: false, reason: "review")], manual: .keep)]])
    let audio = AudioAnalyzer.summarize(envelope: [], duration: clip.duration)
    let next = DetectionRunner.run(clip: clip, analysis: audio.analysis, transcript: transcript, settings: .init(), existing: existing)
    #expect(next.tokens[clip.id]?[word]?.manual == .keep)
    #expect(next.tokens[clip.id]?[word]?.marks.count == 2)
}

@Test func delayedDetectorResultPreservesNewManualAndClaudeDecisions() {
    let id = UUID()
    let generated = EditState(tokens: [id: [.word(0): .init(marks: [.init(source: .filler, cut: true, reason: "um")])]])
    let current = EditState(tokens: [id: [.word(0): .init(marks: [.init(source: .llm, cut: false, reason: "review")], manual: .keep)]])
    let merged = DetectionRunner.mergeLocal(generated, into: current, clips: [id])
    #expect(merged.tokens[id]?[.word(0)]?.manual == .keep)
    #expect(merged.tokens[id]?[.word(0)]?.marks.map(\.source) == [.llm, .filler])
}

@Test func proofRetakesCannotBothBeAutomaticallyCut() {
    let clip = fixtureClip(duration: 20)
    let words = testWords("And the proof is about 200 lines... And the proof is about 200,000 lines of ROCQ.")
    let detected = RetakeDetector.detect(words: words, runs: [], settings: .init())
    #expect(detected.groups.count == 1)
    var edit = EditState(tokens: [clip.id: detected.marks.mapValues { TokenState(marks: [$0]) }])
    for i in 7..<words.count { edit.tokens[clip.id, default: [:]][.word(i), default: .init()].marks.append(.init(source: .llm, cut: true, reason: "retake: repeated proof", group: "llm-0")) }
    let safe = RetakeReconciler.reconcile(edit, clip: clip.id, words: words, runs: [], settings: .init())
    #expect((0..<7).allSatisfy { safe.tokens[clip.id]?[.word($0)]?.decision.isCut == true })
    #expect((7..<words.count).allSatisfy { safe.tokens[clip.id]?[.word($0)]?.decision.isCut != true })
    #expect(safe.tokens[clip.id]?[.word(7)]?.marks.first(where: { $0.source == .llm })?.cut == false)
}
@Test func shortReorderedFalseStartButNotCompletedAnaphora() {
    let result = RetakeDetector.detect(words: testWords("where software correct... where correct software is absolutely critical."), runs: [], settings: .init())
    #expect((0..<3).allSatisfy { result.marks[.word($0)]?.cut == true })
    #expect((3..<10).allSatisfy { result.marks[.word($0)]?.cut != true })
    let safe = RetakeDetector.detect(words: testWords("Where software works. Where software fails is important."), runs: [], settings: .init())
    #expect(!safe.marks.values.contains { $0.cut })
}

@Test func retakeReconciliationPreservesManualIntentAndDemotesWholeStraddlingRange() {
    let words = testWords("The program is now safe. The program is now safe. Welcome home.")
    let clip = fixtureClip(duration: 20)
    var edit = EditState(tokens: [clip.id: RetakeDetector.detect(words: words, runs: [], settings: .init()).marks.mapValues { .init(marks: [$0]) }])
    for i in 5..<words.count { edit.tokens[clip.id, default: [:]][.word(i), default: .init()].marks.append(.init(source: .llm, cut: true, reason: "retake", group: "straddles")) }
    let safe = RetakeReconciler.reconcile(edit, clip: clip.id, words: words, runs: [], settings: .init())
    #expect((5..<words.count).allSatisfy { safe.tokens[clip.id]?[.word($0)]?.decision.isCut != true })
    for i in words.indices { edit.tokens[clip.id, default: [:]][.word(i), default: .init()].manual = .cut }
    let manual = RetakeReconciler.reconcile(edit, clip: clip.id, words: words, runs: [], settings: .init())
    #expect(words.indices.allSatisfy { manual.tokens[clip.id]?[.word($0)]?.manual == .cut })
}
@Test func disablingAICutsIsReversibleAndManualOverridesStillWin() {
    let clip = fixtureClip(), mark = Mark(source: .llm, cut: true, reason: "filler")
    var project = ProjectManifest(clips: [clip]); project.settings.cleanup.cutAI = false
    project.edit = .init(tokens: [clip.id: [.word(0): .init(marks: [mark]), .word(1): .init(marks: [mark], manual: .cut)]])
    project.edit = RetakeReconciler.project(project, audio: [:], transcripts: [:])
    #expect(project.edit.tokens[clip.id]?[.word(0)]?.decision.isCut == false)
    #expect(project.edit.tokens[clip.id]?[.word(1)]?.decision.isCut == true)
    project.settings.cleanup.cutAI = true
    project.edit = RetakeReconciler.project(project, audio: [:], transcripts: [:])
    #expect(project.edit.tokens[clip.id]?[.word(0)]?.decision.isCut == true)
}

@Test func silenceExpansionCannotCutIntoTheProtectedCompleteTake() {
    let words = testWords("And the proof is about 200 lines... And the proof is about 200,000 lines of ROCQ.")
    let clip = fixtureClip(duration: 20)
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: words)
    let audio = AnalyzedAudio(analysis: .init(frameCount: 0, noiseFloorDB: -50, thresholdDB: -40, runs: [.init(start: 1.6, end: 3.2)], chunks: []), envelope: [])
    var project = ProjectManifest(clips: [clip])
    project.edit = DetectionRunner.run(clip: clip, analysis: audio.analysis, transcript: transcript, settings: .init(), existing: .init())
    let ranges = CutPlanner.plan(project, audio: [clip.id: audio], transcripts: [clip.id: transcript])
    for word in words.dropFirst(7) {
        #expect(ranges[0].contains { $0.start <= word.start + 1e-8 && $0.end >= word.end - 1e-8 })
    }
}
