import Foundation
import Testing
@testable import GoatlingCore

private func uxAudio(runs: [SilentRun], duration: Double, voiced: [TimeSpan]) -> AnalyzedAudio {
    let bytes = (0..<Int(duration * 100)).map { i -> UInt8 in voiced.contains { Double(i) / 100 >= $0.start && Double(i) / 100 < $0.end } ? 90 : 10 }
    return .init(analysis: .init(frameCount: bytes.count, noiseFloorDB: -90, thresholdDB: -40, runs: runs, chunks: []), envelope: bytes)
}
private func checkPartition(_ result: ClipPartition, duration: Double, count: Int) {
    #expect(result.words.count == count)
    #expect(result.pieces.first?.span.start == 0)
    #expect(result.pieces.last?.span.end == duration)
    #expect(result.pieces.allSatisfy { $0.span.end > $0.span.start })
    #expect(zip(result.pieces, result.pieces.dropFirst()).allSatisfy { abs($0.span.end - $1.span.start) < 1e-9 })
    #expect(Set(result.pieces.compactMap { p -> Int? in if case .word(let i) = p.token { return i }; return nil }).count == count)
    for word in result.words { #expect(word.end - word.start >= min(0.06, duration / Double(max(1, count))) - 1e-8) }
}
@Test func partitionPauseWinsInsideWhisperWordAndEveryInstantHasOneOwner() {
    let words = [Word(text: "compiler", start: 9.86, end: 11.54), .init(text: "proof", start: 11.6, end: 12)]
    let runs = [SilentRun(start: 10.2, end: 11.4)]
    let audio = uxAudio(runs: runs, duration: 13, voiced: [.init(9.86, 10.2), .init(11.6, 12)])
    let result = Partition.resolve(words: words, runs: runs, duration: 13, audio: audio)
    checkPartition(result, duration: 13, count: 2)
    #expect(result.words[0].start == 9.86 && result.words[0].end == 10.2)
    #expect(result.piece(at: 10.8)?.token == .gap(0))
    #expect(result.piece(at: 11.45)?.token == .hole(.gap(0)))
    #expect(Partition.resolve(words: result.words, runs: runs, duration: 13, audio: audio) == result)
}
@Test func fullySilentAndOverlappingWordsSurviveWithMinimumDuration() {
    let words = [Word(text: "one", start: 0.4, end: 0.4), .init(text: "two", start: 0.4, end: 1), .init(text: "three", start: 0.6, end: 1.2)]
    let result = Partition.resolve(words: words, runs: [.init(start: 0, end: 2), .init(start: 0.5, end: 1.5)], duration: 2)
    checkPartition(result, duration: 2, count: 3)
    #expect(result.words.map(\.text) == words.map(\.text))
}
@Test func partitionCoverageIncludesTinyHolesAndClipsWithoutTranscription() {
    let result = Partition.resolve(words: [.init(text: "a", start: 0, end: 0.5), .init(text: "b", start: 0.51, end: 1)], runs: [], duration: 1)
    checkPartition(result, duration: 1, count: 2)
    #expect(result.piece(at: 0.505)?.token == .hole(.word(0)))
    checkPartition(Partition.resolve(words: [], runs: [.init(start: 0.3, end: 0.8)], duration: 1), duration: 1, count: 0)
}
@Test func partitionInvariantAcrossDenseOverlaps() {
    for n in 1...30 {
        let words = (0..<n).map { Word(text: "w\($0)", start: Double($0) * 0.12, end: Double($0) * 0.12 + 0.3) }
        let runs = (0..<n).map { SilentRun(start: Double($0) * 0.15, end: Double($0) * 0.15 + 0.1) }
        checkPartition(Partition.resolve(words: words, runs: runs, duration: 6), duration: 6, count: n)
    }
}
@Test func wallLabelsClassifyBothNeighboursWithMillisecondSourceTime() throws {
    let words = [Word(text: "the", start: 0, end: 0.5), .init(text: "proof", start: 0.5, end: 1)]
    let pieces = Partition.segments(words: words, runs: [.init(start: 1, end: 1.42)], duration: 2)
    func label(_ token: TokenID, _ leading: Bool) throws -> String {
        let piece = try #require(pieces.first { $0.token == token })
        return PartitionWalls.label(edge: .init(token: token, leading: leading, span: piece.span), pieces: pieces, words: words)
    }
    #expect(try label(.word(0), false).contains("word ‘the’ 0.500 s | word ‘proof’ 0.500 s"))
    #expect(try label(.gap(0), true).contains("word ‘proof’ 0.500 s | pause 0.420 s"))
    #expect(try label(.gap(0), false).contains("pause 0.420 s | untranscribed 0.580 s\n00:00:01.420"))
}
@Test func stackedWallHitTestingUsesBothAxesAtHighAndLowZoom() throws {
    let pieces = Partition.segments(words: [.init(text: "a", start: 0, end: 1), .init(text: "b", start: 1, end: 2)], runs: [], duration: 2)
    for scale in [2.0, 100.0] {
        let grips = PartitionWalls.layout(pieces, scale: scale)
        let shared = try #require(grips.first { $0.shared && $0.time == 1 })
        #expect(PartitionWalls.hit(grips, time: 1, yFraction: shared.yFraction, scale: scale, height: 180) == shared)
        let sides = grips.filter { !$0.shared && $0.time == 1 }
        #expect(sides.count == 2 && sides[0].yFraction != sides[1].yFraction)
        for grip in sides { #expect(PartitionWalls.hit(grips, time: 1, yFraction: grip.yFraction, scale: scale, height: 180) == grip) }
        #expect(PartitionWalls.hit(grips, time: 1, yFraction: -1, scale: scale, height: 180) == nil)
    }
}
@Test func splitWallFreezesNeighbourAndLeavesAHoleOneSnapshotCanUndo() throws {
    let clip = fixtureClip(duration: 3)
    let raw = [Word(text: "compiler", start: 0, end: 2.5)]
    let runs = [SilentRun(start: 1, end: 2.5)]
    let pieces = Partition.segments(words: raw, runs: runs, duration: 3)
    let pause = try #require(pieces.first { $0.token == .gap(0) })
    let before = EditState()
    let moved = PartitionWalls.move(clip: clip.id, pieces: pieces, members: [.init(token: .gap(0), leading: true, span: pause.span)], from: 1, to: 1.4, duration: 3, edit: before)
    var cache = PartitionCache()
    let after = cache.resolve(clip: clip.id, words: raw, runs: runs, duration: 3, edit: moved)
    #expect(after.tokenSpans[.word(0)] == .init(0, 1))
    #expect(after.tokenSpans[.hole(.word(0))] == .init(1, 1.4))
    var undo = UndoStack<EditState>(); undo.push(before, label: "Move boundary")
    #expect(undo.undo(current: moved) == before)
    #expect(!undo.canUndo)
}
@Test func wordTextRoundtripRevertSubtitlesAndCutPlanningAreIndependent() throws {
    let clip = fixtureClip(duration: 3, fps: 100)
    let words = [Word(text: "compiler", start: 0, end: 1), .init(text: "bad", start: 1, end: 1.5), .init(text: "proof", start: 1.5, end: 2)]
    let transcript = ClipTranscript(clipID: clip.id, source: clip.media, words: words)
    var project = ProjectManifest(clips: [clip]); project.edit.tokens[clip.id] = [.word(1): .init(manual: .cut)]
    let before = project.edit, ranges = CutPlanner.plan(project, audio: [:], transcripts: [clip.id: transcript])
    project.edit.setText("verified compiler", clip: clip.id, word: 0)
    #expect(try JSONCoding.decoder().decode(EditState.self, from: JSONCoding.encoder().encode(project.edit)) == project.edit)
    #expect(CutPlanner.plan(project, audio: [:], transcripts: [clip.id: transcript]) == ranges)
    let map = TimelineMap(durations: [3], keepRanges: ranges)
    let cues = SRTWriter.cues(project: project, transcripts: [clip.id: transcript], map: map)
    #expect(cues.map(\.text).joined(separator: " ") == "verified compiler proof")
    #expect(transcript.words == words && project.edit.tokens == before.tokens && project.edit.wordTimings == before.wordTimings)
    project.edit.setText("  ", clip: clip.id, word: 0)
    #expect(project.edit == before)
    let legacy = try JSONCoding.decoder().decode(EditState.self, from: Data("{\"tokens\":{}}".utf8))
    #expect(legacy.wordText.isEmpty)
}
@Test func partitionCacheInvalidatesOnlyGeometryInputs() {
    let clip = fixtureClip(duration: 3), words = [Word(text: "word", start: 0, end: 1)]
    let runs = [SilentRun(start: 1, end: 2)]
    var cache = PartitionCache(), edit = EditState(), duration = 3.0
    var audio = uxAudio(runs: runs, duration: 3, voiced: [.init(0, 1)])
    func resolve(_ words: [Word], _ runs: [SilentRun]) { cache.resolve(clip: clip.id, words: words, runs: runs, duration: duration, audio: audio, edit: edit) }
    resolve(words, runs); let first = cache.generation
    edit.setText("edited", clip: clip.id, word: 0); edit.tokens[clip.id] = [.word(0): .init(manual: .cut)]
    resolve(words, runs); #expect(cache.generation == first)
    edit.wordTimings[clip.id] = [0: .init(0, 0.8)]; resolve(words, runs); #expect(cache.generation == first + 1)
    edit.gapTimings[clip.id] = [0: .init(1.2, 2)]; resolve(words, runs); #expect(cache.generation == first + 2)
    audio.envelope[0] = 70; resolve(words, runs); #expect(cache.generation == first + 3)
    resolve(words, [.init(start: 1, end: 2.2)]); #expect(cache.generation == first + 4)
    resolve([.init(text: "replacement", start: 0.1, end: 1)], runs); #expect(cache.generation == first + 5)
    duration = 4; resolve(words, runs); #expect(cache.generation == first + 6)
}
@Test func pauseCutAndSubtitlesUseSameEffectiveSpeechAndProtectKeptWords() {
    let clip = fixtureClip(duration: 4, fps: 100)
    let raw = [Word(text: "compiler.", start: 0.2, end: 2.4), .init(text: "proof.", start: 3, end: 3.5)]
    let runs = [SilentRun(start: 1, end: 2.4)]
    let audio = uxAudio(runs: runs, duration: 4, voiced: [.init(0.2, 1), .init(3, 3.5)])
    var project = ProjectManifest(clips: [clip]); project.edit.tokens[clip.id] = [.gap(0): .init(manual: .cut)]; project.settings.cleanup.pauseTarget = 0
    let ranges = CutPlanner.keepRanges(clip: clip, words: raw, audio: audio, edit: project.edit, settings: project.settings.cleanup)
    #expect(ranges == [.init(0, 1), .init(2.4, 4)])
    let cues = SRTWriter.cues(project: project, transcripts: [clip.id: .init(clipID: clip.id, source: clip.media, words: raw)], map: .init(durations: [4], keepRanges: [ranges]), audio: [clip.id: audio])
    #expect(cues.first?.end == 1)
    #expect(cues.last?.text == "proof.")
}

@Test func movingOneFragmentOfAPausePreservesItsOtherFragments() throws {
    let clip = fixtureClip(duration: 2)
    let words = [Word(text: "quiet", start: 0.5, end: 0.7)]
    let runs = [SilentRun(start: 0, end: 2)]
    let pieces = Partition.segments(words: words, runs: runs, duration: 2)
    let fragments = pieces.filter { $0.token == .gap(0) }
    #expect(fragments.count == 2)
    let moved = PartitionWalls.move(clip: clip.id, pieces: pieces, members: [.init(token: .gap(0), leading: true, span: fragments[1].span)], from: fragments[1].span.start, to: 0.9, duration: 2, edit: .init())
    var cache = PartitionCache()
    let result = cache.resolve(clip: clip.id, words: words, runs: runs, duration: 2, edit: moved)
    #expect(result.pieces.first == fragments.first)
    #expect(result.piece(at: 0.8)?.token == .hole(.word(0)))
    #expect(result.piece(at: 1)?.token == .gap(0))
    #expect(try JSONCoding.decoder().decode(EditState.self, from: JSONCoding.encoder().encode(moved)) == moved)
}
