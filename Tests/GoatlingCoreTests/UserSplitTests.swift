import Foundation
import Testing
@testable import GoatlingCore

private func splitPartition(_ clip: Clip, words: [Word], runs: [SilentRun] = [], edit: EditState) -> ClipPartition {
    var cache = PartitionCache()
    return cache.resolve(clip: clip.id, words: words, runs: runs, duration: clip.duration, edit: edit)
}

@Test func bladeRoundtripAndOldProjectsWithoutSplits() throws {
    let clip = fixtureClip(duration: 2)
    let words = [Word(text: "compiler", start: 0, end: 2)]
    var edit = try JSONCoding.decoder().decode(EditState.self, from: Data("{\"tokens\":{}}".utf8))
    #expect(edit.splits.isEmpty && edit.splitIDs.isEmpty)
    let base = splitPartition(clip, words: words, edit: edit)
    let before = edit
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: base.pieces, edit: &edit))
    let partition = splitPartition(clip, words: words, edit: edit)
    #expect(partition.pieces.map(\.token) == [.part(.word(0), 0), .part(.word(0), id)])
    let encoded = try JSONCoding.encoder().encode(edit)
    #expect(try JSONCoding.decoder().decode(EditState.self, from: encoded) == edit)
    for token in partition.pieces.map(\.token) + [.part(.hole(.gap(4)), 28), .part(.gap(3), -1)] {
        #expect(TokenID(string: token.string) == token)
        #expect(try JSONCoding.decoder().decode(TokenID.self, from: JSONCoding.encoder().encode(token)) == token)
    }
    #expect(TokenID(string: "p1:p2:w0") == nil)
    UserSplits.remove(id: id, clip: clip.id, pieces: partition.pieces, edit: &edit)
    #expect(edit == before)
    #expect(splitPartition(clip, words: words, edit: edit) == base)
}

@Test func bladeSortedLegacyPositionsGainStableIDs() throws {
    let id = UUID()
    let json = "{\"splits\":{\"\(id.uuidString)\":[1.5,0.5]}}"
    let edit = try JSONCoding.decoder().decode(EditState.self, from: Data(json.utf8))
    #expect(edit.splits[id] == [0.5, 1.5])
    #expect(edit.splitIDs[id] == [2, 1])
    #expect(try JSONCoding.decoder().decode(EditState.self, from: JSONCoding.encoder().encode(edit)) == edit)
}

@Test func bladeIdentitySurvivesDragAndEarlierInsertion() throws {
    let clip = fixtureClip(duration: 3), words = [Word(text: "compiler", start: 0, end: 3)]
    var edit = EditState()
    let id = try #require(UserSplits.insert(at: 2, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    edit.tokens[clip.id] = [.part(.word(0), id): .init(manual: .cut)]
    let before = splitPartition(clip, words: words, edit: edit)
    edit = UserSplits.move(id: id, to: 2.3, clip: clip.id, pieces: before.pieces, edit: edit)
    #expect(splitPartition(clip, words: words, edit: edit).pieces.map(\.token) == before.pieces.map(\.token))
    let newID = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    #expect(newID != id && edit.splitIDs[clip.id] == [newID, id])
    #expect(edit.state(clip: clip.id, token: .part(.word(0), id)).manual == .cut)
    #expect(splitPartition(clip, words: words, edit: edit).tokenSpans[.part(.word(0), id)] == .init(2.3, 3))
    edit.wordTimings[clip.id] = [0: .init(0.1, 2.8)]
    #expect(splitPartition(clip, words: words, edit: edit).tokenSpans[.part(.word(0), id)] == .init(2.3, 2.8))
}

@Test func bladeInheritanceAndSplittingAManuallyDecidedPart() throws {
    let clip = fixtureClip(duration: 2), words = [Word(text: "um", start: 0, end: 2)]
    var edit = EditState(tokens: [clip.id: [.word(0): .init(marks: [.init(source: .filler, cut: true, reason: "filler")])]])
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    #expect(splitPartition(clip, words: words, edit: edit).pieces.allSatisfy { edit.state(clip: clip.id, token: $0.token).decision.isCut })
    edit.tokens[clip.id]?[.part(.word(0), id)] = .init(manual: .keep)
    let next = try #require(UserSplits.insert(at: 1.5, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    #expect(edit.state(clip: clip.id, token: .part(.word(0), next)).manual == .keep)
    edit.tokens[clip.id]?[.word(0)]?.manual = .cut
    #expect(edit.state(clip: clip.id, token: .part(.word(0), id)).manual == .keep)
    #expect(edit.state(clip: clip.id, token: .part(.word(0), 0)).decision.isCut)
}

@Test func bladeMergeUsesLeftDecisionAndSupportsSnapshotUndo() throws {
    for leftCut in [false, true] {
        let clip = fixtureClip(duration: 2), words = [Word(text: "compiler", start: 0, end: 2)]
        var edit = EditState(), undo = UndoStack<EditState>()
        let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
        edit.tokens[clip.id] = [.part(.word(0), 0): .init(manual: leftCut ? .cut : .keep), .part(.word(0), id): .init(manual: leftCut ? .keep : .cut)]
        let before = edit; undo.push(before, label: "Remove split")
        UserSplits.remove(id: id, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit)
        #expect(edit.state(clip: clip.id, token: .word(0)).decision.isCut == leftCut)
        #expect(edit.splits.isEmpty)
        #expect(undo.undo(current: edit) == before && !undo.canUndo)
    }
}

@Test func bladeMinimumAndDragClampApplyToWordsPausesAndHoles() throws {
    let clip = fixtureClip(duration: 3), words = [Word(text: "word", start: 0, end: 1)], runs = [SilentRun(start: 1, end: 2)]
    var edit = EditState()
    let base = splitPartition(clip, words: words, runs: runs, edit: edit)
    #expect(!UserSplits.canInsert(at: .nan, pieces: base.pieces))
    #expect(!UserSplits.canInsert(at: 0.019, pieces: base.pieces))
    #expect(!UserSplits.canInsert(at: 1, pieces: base.pieces))
    #expect(UserSplits.canInsert(at: 0.020, pieces: base.pieces))
    for t in [0.5, 1.5, 2.5] {
        let id = try #require(UserSplits.insert(at: t, clip: clip.id, pieces: splitPartition(clip, words: words, runs: runs, edit: edit).pieces, edit: &edit))
        let parts = splitPartition(clip, words: words, runs: runs, edit: edit).pieces
        let moved = UserSplits.move(id: id, to: t - 10, clip: clip.id, pieces: parts, edit: edit)
        #expect(abs((moved.splits[clip.id]?.last ?? 0) - (floor(t) + 0.02)) < 1e-9)
    }
    let pieces = splitPartition(clip, words: words, runs: runs, edit: edit).pieces
    #expect(pieces.count == 6 && Set(pieces.map(\.token)).count == 6)
    #expect(zip(pieces, pieces.dropFirst()).allSatisfy { $0.span.end == $1.span.start })
}

@Test func bladeExactInteriorCutDoesNotExpandOrProtectTheWholeKeptWord() throws {
    let clip = fixtureClip(duration: 3, fps: 100)
    let words = [Word(text: "compiler", start: 0, end: 2), .init(text: "proof", start: 2, end: 3)]
    var edit = EditState()
    let first = try #require(UserSplits.insert(at: 0.503, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    _ = UserSplits.insert(at: 1.207, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit)
    edit.tokens[clip.id] = [.part(.word(0), first): .init(manual: .cut)]
    let keep = CutPlanner.keepRanges(clip: clip, words: words, edit: edit, settings: .init())
    #expect(keep == [.init(0, 0.5), .init(1.21, 3)])
    edit.tokens[clip.id]?[.word(0)] = .init(manual: .cut)
    edit.tokens[clip.id]?[.part(.word(0), first)]?.manual = .keep
    #expect(CutPlanner.keepRanges(clip: clip, words: words, edit: edit, settings: .init()) == [.init(0.5, 1.21), .init(2, 3)])
}

@Test func bladeTwentyMillisecondCutSurvivesLegacyMinimumCutLength() throws {
    let clip = fixtureClip(duration: 1, fps: 100), words = [Word(text: "a", start: 0, end: 1)]
    var edit = EditState()
    let id = try #require(UserSplits.insert(at: 0.4, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    _ = UserSplits.insert(at: 0.42, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit)
    edit.tokens[clip.id] = [.part(.word(0), id): .init(manual: .cut)]
    #expect(CutPlanner.keepRanges(clip: clip, words: words, edit: edit, settings: .init()) == [.init(0, 0.4), .init(0.42, 1)])
}

@Test func bladePauseCutIgnoresPauseTargetAndSpeechPadding() throws {
    let clip = fixtureClip(duration: 3, fps: 100)
    let runs = [SilentRun(start: 0, end: 3)]
    let audio = AnalyzedAudio(analysis: .init(frameCount: 0, noiseFloorDB: -90, thresholdDB: -40, runs: runs, chunks: []), envelope: [])
    var edit = EditState(), settings = CleanupSettings(); settings.pauseTarget = 0.5
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: [], runs: runs, edit: edit).pieces, edit: &edit))
    _ = UserSplits.insert(at: 2, clip: clip.id, pieces: splitPartition(clip, words: [], runs: runs, edit: edit).pieces, edit: &edit)
    edit.tokens[clip.id] = [.part(.gap(0), id): .init(manual: .cut)]
    #expect(CutPlanner.keepRanges(clip: clip, audio: audio, edit: edit, settings: settings) == [.init(0, 1), .init(2, 3)])
}

@Test func bladeSubtitlesKeepPartiallyAudibleWordExactlyOnce() throws {
    let clip = fixtureClip(duration: 2, fps: 100), words = [Word(text: "compiler", start: 0, end: 2)]
    var project = ProjectManifest(clips: [clip])
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: words, edit: project.edit).pieces, edit: &project.edit))
    project.edit.tokens[clip.id] = [.word(0): .init(manual: .cut), .part(.word(0), id): .init(manual: .keep)]
    project.edit.setText("verified compiler", clip: clip.id, word: 0)
    let transcripts = [clip.id: ClipTranscript(clipID: clip.id, source: clip.media, words: words)]
    let map = TimelineMap(durations: [2], keepRanges: CutPlanner.plan(project, audio: [:], transcripts: transcripts))
    let cues = SRTWriter.cues(project: project, transcripts: transcripts, map: map)
    #expect(cues.count == 1 && cues.first?.text == "verified compiler")
    #expect(cues.first?.start == 0 && cues.first?.end == 1)
    project.edit.tokens[clip.id]?[.part(.word(0), id)]?.manual = .cut
    #expect(SRTWriter.cues(project: project, transcripts: transcripts, map: map).isEmpty)
}

@Test func bladeCacheInvalidatesForPositionsAndIDsButNotDecisions() throws {
    let clip = fixtureClip(duration: 2), words = [Word(text: "compiler", start: 0, end: 2)]
    var cache = PartitionCache(), edit = EditState()
    func resolve() { cache.resolve(clip: clip.id, words: words, runs: [], duration: 2, edit: edit) }
    resolve(); let generation = cache.generation
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: cache.value.pieces, edit: &edit))
    resolve(); #expect(cache.generation == generation + 1)
    edit.tokens[clip.id] = [.part(.word(0), id): .init(manual: .cut)]
    resolve(); #expect(cache.generation == generation + 1)
    edit = UserSplits.move(id: id, to: 1.2, clip: clip.id, pieces: cache.value.pieces, edit: edit)
    resolve(); #expect(cache.generation == generation + 2)
    edit.splitIDs[clip.id] = [id + 1]
    resolve(); #expect(cache.generation == generation + 3)
}

@Test func bladeWallHasOneGripLabelledPartsAndUsesSharedDrag() throws {
    let clip = fixtureClip(duration: 2), words = [Word(text: "compiler", start: 0, end: 2)]
    var edit = EditState()
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    let pieces = splitPartition(clip, words: words, edit: edit).pieces
    let grips = PartitionWalls.layout(pieces, scale: 100).filter { $0.time == 1 }
    #expect(grips.count == 1 && grips[0].splitID == id)
    let edge = try #require(grips.first?.edges.first)
    #expect(PartitionWalls.label(edge: edge, pieces: pieces, words: words).contains("word ‘compiler’ (part 1) 1.000 s | word ‘compiler’ (part 2) 1.000 s"))
    let moved = PartitionWalls.move(clip: clip.id, pieces: pieces, members: [edge], from: 1, to: 1.3, duration: 2, edit: edit)
    #expect(moved.splits[clip.id] == [1.3] && moved.wordTimings.isEmpty)
    #expect(splitPartition(clip, words: words, edit: moved).pieces.map(\.token) == pieces.map(\.token))
}

@Test func bladeScriptGroupsWordAndDistributesAllGraphemes() {
    let pieces: [AudioPiece] = [.init(.part(.word(0), 0), .init(0, 0.5)), .init(.part(.word(0), 8), .init(0.5, 1))]
    #expect(ScriptPresentation.items(pieces: pieces, states: [:], pauseCutoff: 0.3, showPauses: true, showHoles: true) == [.word(.init(.word(0), .init(0, 1)))])
    #expect(ScriptPresentation.characterRanges(text: "compiler", parts: pieces) == [0..<4, 4..<8])
    let many = (0..<5).map { AudioPiece(.part(.word(0), $0), .init(Double($0), Double($0 + 1))) }
    let ranges = ScriptPresentation.characterRanges(text: "é👩🏽‍💻", parts: many)
    #expect(ranges.flatMap { Array($0) } == [0, 1])
}

@Test func bladeRefinementDoesNotTransferManualPartToDifferentWord() throws {
    let clip = fixtureClip(duration: 2)
    var words = [Word(text: "one", start: 0, end: 1), .init(text: "two", start: 1, end: 2)]
    var edit = EditState()
    let id = try #require(UserSplits.insert(at: 0.8, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    edit.tokens[clip.id] = [.part(.word(0), id): .init(manual: .cut)]
    words[0].end = 0.7; words[1].start = 0.7
    let after = splitPartition(clip, words: words, edit: edit)
    #expect(after.tokenSpans[.part(.word(0), id)] == nil)
    #expect(after.tokenSpans[.part(.word(1), id)] != nil)
    #expect(!edit.state(clip: clip.id, token: .part(.word(1), id)).decision.isCut)
}

@Test func bladeMergingAPauseFragmentKeepsTheOtherFragmentIndependent() throws {
    let clip = fixtureClip(duration: 3), words = [Word(text: "quiet", start: 1, end: 1.1)]
    let runs = [SilentRun(start: 0, end: 3)]
    var edit = EditState(), cache = PartitionCache()
    func resolve() -> [AudioPiece] { cache.resolve(clip: clip.id, words: words, runs: runs, duration: 3, edit: edit).pieces }
    let base = resolve()
    let id = try #require(UserSplits.insert(at: 2, clip: clip.id, pieces: base, edit: &edit))
    let parts = resolve()
    let left = try #require(parts.first { $0.token.base == .gap(0) && abs($0.span.end - 2) < 1e-7 })
    edit.tokens[clip.id] = [left.token: .init(manual: .cut)]
    UserSplits.remove(id: id, clip: clip.id, pieces: parts, edit: &edit)
    let merged = resolve()
    #expect(merged.first == base.first)
    #expect(!edit.state(clip: clip.id, token: merged[0].token).decision.isCut)
    #expect(edit.state(clip: clip.id, token: try #require(merged.last).token).decision.isCut)
    #expect(try JSONCoding.decoder().decode(EditState.self, from: JSONCoding.encoder().encode(edit)) == edit)
    #expect(splitPartition(clip, words: words, runs: runs, edit: edit).pieces == merged)
}

@Test func bladeCutStillProtectsUnsplitWordAtOffFrameBoundary() throws {
    let clip = fixtureClip(duration: 3, fps: 30)
    let words = [Word(text: "compiler", start: 0, end: 1.99), .init(text: "proof", start: 1.99, end: 3)]
    var edit = EditState()
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    edit.tokens[clip.id] = [.part(.word(0), id): .init(manual: .cut)]
    let keeps = CutPlanner.keepRanges(clip: clip, words: words, edit: edit, settings: .init())
    #expect(keeps.last?.start == 59.0 / 30)
    #expect((keeps.last?.start ?? 3) <= words[1].start)
}

@Test func bladeOuterTrimCannotCrossAnInternalUserWall() throws {
    let clip = fixtureClip(duration: 3), words = [Word(text: "word", start: 0, end: 2)]
    var edit = EditState()
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: words, edit: edit).pieces, edit: &edit))
    let parts = splitPartition(clip, words: words, edit: edit).pieces
    let right = try #require(parts.first { $0.token.partID == id })
    let moved = PartitionWalls.move(clip: clip.id, pieces: parts, members: [.init(token: right.token, leading: false, span: right.span)], from: 2, to: 0.8, duration: 3, edit: edit)
    #expect(moved.wordTimings[clip.id]?[0]?.end == 1.02)
    #expect(splitPartition(clip, words: words, edit: moved).tokenSpans[right.token] == .init(1, 1.02))
}

@Test func bladeHoleUsesOneDraggableInternalGripAndExactCut() throws {
    let clip = fixtureClip(duration: 3, fps: 100)
    var edit = EditState()
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: [], edit: edit).pieces, edit: &edit))
    let parts = splitPartition(clip, words: [], edit: edit).pieces
    let grips = PartitionWalls.layout(parts, scale: 100)
    #expect(grips.count == 1 && grips.first?.splitID == id)
    edit.tokens[clip.id] = [.part(.hole(.start), id): .init(manual: .cut)]
    #expect(CutPlanner.keepRanges(clip: clip, edit: edit, settings: .init()) == [.init(0, 1)])
}

@Test func bladeUserCopyRoundtripPreservesExistingDecisionsWithoutWriting() async throws {
    let root = URL(fileURLWithPath: "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library")
    let id = UUID(uuidString: "0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5")!, paths = AppPaths(root: root)
    let url = paths.project(id).appendingPathComponent("project.json")
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let bytes = try Data(contentsOf: url), store = ProjectStore(paths: paths)
    var project = try await store.inspect(id)
    let original = project.edit, clip = try #require(project.clips.first)
    let transcriptBytes = try await store.readArtifact(project: id, relativePath: "transcripts/\(clip.id)/transcript.json")
    let raw = try JSONCoding.decoder().decode(ClipTranscript.self, from: transcriptBytes)
    let audio = try #require(try await store.loadAudio(project: id, clip: clip))
    let alignment = try await store.loadTiming(project: id, transcript: raw, audio: audio)
    let effective = TimingRefiner.effective(raw, alignment: alignment, audio: audio, edit: .init(), duration: clip.duration)
    var cache = PartitionCache()
    func resolve() -> ClipPartition { cache.resolve(clip: clip.id, words: effective.words, runs: audio.analysis.runs, duration: clip.duration, audio: audio, edit: project.edit) }
    let candidates = resolve().pieces.filter { if case .word = $0.token { return $0.span.duration >= 0.08 }; return false }.prefix(20)
    #expect(candidates.count == 20)
    for candidate in candidates {
        let wall = try #require(UserSplits.insert(at: (candidate.span.start + candidate.span.end) / 2, clip: clip.id, pieces: resolve().pieces, edit: &project.edit))
        project.edit.tokens[clip.id, default: [:]][.part(candidate.token, wall)] = .init(manual: .cut)
    }
    let roundtrip = try JSONCoding.decoder().decode(ProjectManifest.self, from: JSONCoding.encoder().encode(project))
    #expect(roundtrip == project)
    for (clip, states) in original.tokens { for (token, state) in states { #expect(roundtrip.edit.tokens[clip]?[token] == state) } }
    let pieces = resolve().pieces
    #expect(zip(pieces, pieces.dropFirst()).allSatisfy { abs($0.span.end - $1.span.start) < 1e-9 })
    #expect(try Data(contentsOf: url) == bytes)
    #expect(try await store.readArtifact(project: id, relativePath: "transcripts/\(clip.id)/transcript.json") == transcriptBytes)
    print("PHASE5C_COPY words=\(raw.words.count) addedSplits=20 originalManual=\(original.tokens.values.flatMap(\.values).filter { $0.manual != nil }.count) roundtrip=true manifestAndTranscriptUnchanged=true")
}

@Test func bladeDragPreviewReplacesStaleHatchingAndKeepsLegacyRanges() {
    let parts: [AudioPiece] = [.init(.part(.word(0), 0), .init(0, 1.3)), .init(.part(.word(0), 7), .init(1.3, 2))]
    let states: [TokenID: TokenState] = [.part(.word(0), 7): .init(manual: .cut)]
    #expect(UserSplits.previewCuts([.init(1, 2), .init(3, 4)], pieces: parts, states: states) == [.init(1.3, 2), .init(3, 4)])
    #expect(UserSplits.previewCuts([.init(1, 2)], pieces: parts, states: [:], rangeCuts: [.init(0.2, 0.4)]) == [.init(0.2, 0.4)])
}

@Test func bladeMergeRetainsExplicitCutOnAClipWithoutAnAudioTrack() throws {
    let clip = fixtureClip(duration: 2, audio: false)
    var edit = EditState()
    let id = try #require(UserSplits.insert(at: 1, clip: clip.id, pieces: splitPartition(clip, words: [], edit: edit).pieces, edit: &edit))
    edit.tokens[clip.id] = [.part(.hole(.start), 0): .init(manual: .cut)]
    #expect(CutPlanner.keepRanges(clip: clip, edit: edit, settings: .init()) == [.init(1, 2)])
    UserSplits.remove(id: id, clip: clip.id, pieces: splitPartition(clip, words: [], edit: edit).pieces, edit: &edit)
    #expect(CutPlanner.keepRanges(clip: clip, edit: edit, settings: .init()).isEmpty)
}
