import Foundation
import Testing
@testable import GoatlingCore

private func audio(_ runs: [SilentRun], envelope: [UInt8] = []) -> AnalyzedAudio {
    .init(analysis: .init(frameCount: envelope.count, noiseFloorDB: -60, thresholdDB: -50, runs: runs, chunks: []), envelope: envelope)
}
private func decisions(_ clip: Clip, _ ids: [TokenID]) -> EditState {
    .init(tokens: [clip.id: Dictionary(uniqueKeysWithValues: ids.map { ($0, TokenState(manual: .cut)) })])
}
@Test func silencePadding() {
    let clip = fixtureClip(fps: 60)
    let keep = CutPlanner.keepRanges(clip: clip, audio: audio([.init(start: 2, end: 4)]), edit: decisions(clip, [.gap(0)]), settings: .init())
    #expect(abs(keep[0].end - 2.15) < 1e-8)
    #expect(abs(keep[1].start - 3.9) < 1e-8)
}
@Test func fillerSpeechEdgesSnap() {
    let c = fixtureClip(fps: 100)
    let words = [Word(text: "before", start: 0.5, end: 1), Word(text: "um", start: 1, end: 1.4), Word(text: "after", start: 1.4, end: 2)]
    var envelope = [UInt8](repeating: 80, count: 1000); envelope[97] = 10; envelope[143] = 10
    let keep = CutPlanner.keepRanges(clip: c, words: words, audio: audio([], envelope: envelope), edit: decisions(c, [.word(1)]), settings: .init())
    #expect(abs(keep[0].end - 1) < 1e-9)
    #expect(abs(keep[1].start - 1.4) < 1e-9)
}
@Test func fillerBetweenPausesLeavesQuarterSecond() {
    let c = fixtureClip(fps: 100)
    let words = [Word(text: "um", start: 2.3, end: 2.6)]
    let a = audio([.init(start: 2, end: 2.3), .init(start: 2.6, end: 2.9)])
    let keep = CutPlanner.keepRanges(clip: c, words: words, audio: a, edit: decisions(c, [.word(0)]), settings: .init())
    #expect(abs(keep[0].end - 2.15) < 1e-9)
    #expect(abs(keep[1].start - 2.8) < 1e-9)
    #expect(abs((keep[0].end - 2) + (2.9 - keep[1].start) - 0.25) < 1e-9)
}
@Test func adjacentCutsMerge() {
    let c = fixtureClip()
    let w = [Word(text: "a", start: 1, end: 2), Word(text: "b", start: 2.03, end: 3)]
    let keep = CutPlanner.keepRanges(clip: c, words: w, edit: decisions(c, [.word(0),.word(1)]), settings: .init())
    #expect(keep == [.init(0,1), .init(3,10)])
}
@Test func tinyKeptIslandRemoved() {
    let c = fixtureClip()
    let w = [Word(text: "a", start: 1, end: 2), Word(text: "b", start: 2.15, end: 3)]
    #expect(CutPlanner.keepRanges(clip: c, words: w, edit: decisions(c, [.word(0),.word(1)]), settings: .init()) == [.init(0,1), .init(3,10)])
}
@Test func tinyIslandProtectsKeptWord() {
    let c = fixtureClip(fps: 100)
    let w = [Word(text: "a", start: 1, end: 2), Word(text: "kept", start: 1.98, end: 2.18), Word(text: "b", start: 2.15, end: 3)]
    let keep = CutPlanner.keepRanges(clip: c, words: w, edit: decisions(c, [.word(0),.word(2)]), settings: .init())
    #expect(keep.contains(.init(1.98,2.18)))
}
@Test func clipEdgesAndEverythingCut() {
    let c = fixtureClip()
    let words = [Word(text: "a", start: 0.05, end: 1), Word(text: "b", start: 9, end: 9.95)]
    #expect(CutPlanner.keepRanges(clip: c, words: words, edit: decisions(c,[.word(0),.word(1)]), settings: .init()) == [.init(1,9)])
    let all = audio([.init(start: 0,end: 10)])
    #expect(CutPlanner.keepRanges(clip: c, audio: all, edit: decisions(c,[.gap(0)]), settings: .init()).isEmpty)
}
@Test func frameQuantizationAndVFR() {
    var c = fixtureClip(fps: 30)
    let w = [Word(text: "a", start: 1.013, end: 2.022)]
    var keep = CutPlanner.keepRanges(clip: c, words: w, edit: decisions(c,[.word(0)]), settings: .init())
    #expect(keep[0].end == 1)
    #expect(abs(keep[1].start - 61.0/30) < 1e-9)
    c.video?.isVariableFrameRate = true
    keep = CutPlanner.keepRanges(clip: c, words: w, edit: decisions(c,[.word(0)]), settings: .init())
    #expect(abs(keep[0].end - 608.0/600) < 1e-9)
}
@Test func silentVideoIsAlwaysKept() {
    let c = fixtureClip(audio: false)
    #expect(CutPlanner.keepRanges(clip: c, audio: audio([.init(start: 0,end: 10)]), edit: decisions(c,[.gap(0)]), settings: .init()) == [.init(0,10)])
}

@Test func pausesShortenToRequestedLengthIncludingZeroAndManualKeep() {
    let clip = fixtureClip(duration: 10)
    let audio = AnalyzedAudio(analysis: .init(frameCount: 0, noiseFloorDB: -50, thresholdDB: -40, runs: [.init(start: 3, end: 5)], chunks: []), envelope: [])
    var settings = CleanupSettings(), edit = EditState(tokens: [clip.id: [.gap(0): .init(marks: [.init(source: .silence, cut: true, reason: "pause")])]])
    for target in [0.0, 0.5, 1.0, 2.0] {
        settings.pauseTarget = target
        let ranges = CutPlanner.keepRanges(clip: clip, audio: audio, edit: edit, settings: settings)
        #expect(abs(ranges.reduce(0) { $0 + $1.duration } - (8 + target)) < 0.04)
    }
    edit.tokens[clip.id]?[.gap(0)]?.manual = .keep; settings.pauseTarget = 0
    #expect(CutPlanner.keepRanges(clip: clip, audio: audio, edit: edit, settings: settings) == [.init(0, 10)])
}
@Test func handDrawnRangeCutRemovesUntranscribedAudioAndRoundTrips() throws {
    let c = fixtureClip(fps: 100)
    let words = [Word(text: "hello", start: 1, end: 2), Word(text: "there", start: 4, end: 5)]
    var edit = EditState(); edit.rangeCuts[c.id] = [.init(2.5, 3.5)]
    let keep = CutPlanner.keepRanges(clip: c, words: words, audio: audio([]), edit: edit, settings: .init())
    #expect(keep.count == 2)
    #expect(abs(keep[0].end - 2.5) < 1e-8 && abs(keep[1].start - 3.5) < 1e-8)
    let decoded = try JSONDecoder().decode(EditState.self, from: JSONEncoder().encode(edit))
    #expect(decoded.rangeCuts[c.id] == [TimeSpan(2.5, 3.5)])
    #expect(RangeCuts.subtract([.init(2.8, 3.0)], from: [TimeSpan(2.5, 3.5)]) == [TimeSpan(2.5, 2.8), TimeSpan(3.0, 3.5)])
}
@Test func untranscribedHolesArePartitionPiecesThatCanBeCut() throws {
    let c = fixtureClip(fps: 100)
    let words = [Word(text: "hello", start: 1, end: 2), Word(text: "there", start: 4, end: 5)]
    let runs = [SilentRun(start: 2, end: 2.4)]
    let holes = Partition.holes(words: words, runs: runs, duration: c.duration)
    #expect(holes.first?.token == .hole(.start))
    let middle = try #require(holes.first { $0.token == .hole(.gap(0)) })
    #expect(abs(middle.span.start - 2.4) < 1e-9 && abs(middle.span.end - 4) < 1e-9)
    #expect(TokenID(string: TokenID.hole(.gap(0)).string) == .hole(.gap(0)))
    #expect(TokenID(string: "h^") == .hole(.start))
    var edit = EditState(); edit.tokens[c.id] = [.hole(.gap(0)): TokenState(manual: .cut)]
    let keep = CutPlanner.keepRanges(clip: c, words: words, audio: audio(runs), edit: edit, settings: .init())
    #expect(keep.allSatisfy { $0.end <= 2.4 + 1e-6 || $0.start >= 4 - 1e-6 })
    // Moving a pause edge moves the wall; the hole follows.
    edit.gapTimings[c.id] = [0: TimeSpan(2, 3)]
    let moved = Partition.holes(words: words, runs: Partition.effectiveRuns(runs, clip: c.id, edit: edit), duration: c.duration)
    #expect(moved.contains { $0.token == .hole(.gap(0)) && abs($0.span.start - 3) < 1e-9 })
    let decoded = try JSONDecoder().decode(EditState.self, from: JSONEncoder().encode(edit))
    #expect(decoded == edit)
}
