import Foundation
import Testing
@testable import GoatlingCore

private func wallFixture(_ step: Double, count: Int = 8) -> [AudioPiece] {
    (0..<count).map { AudioPiece(.word($0), .init(Double($0) * step, Double($0 + 1) * step)) }
}
@Test func denseWallsStayHiddenEvenOnHoverUntilTheyCanBeGrabbed() {
    let grips = PartitionWalls.layout(wallFixture(0.1), scale: 10)
    #expect(grips.allSatisfy { WallVisibility.decoration($0, pointerTime: nil, scale: 10, bodyHeight: 160) == .hidden })
    #expect(grips.allSatisfy { WallVisibility.decoration($0, pointerTime: $0.time, scale: 10, bodyHeight: 160) == .hidden })
    #expect(grips.allSatisfy { !WallVisibility.grabbable($0, bodyHeight: 160) })
    // An already-active drag stays visible even if its neighbours subsequently coalesce.
    #expect(grips.allSatisfy { WallVisibility.decoration($0, pointerTime: nil, scale: 10, bodyHeight: 160, dragging: true) == .grip })
}
@Test func mediumSpacingDrawsOnlyOneSubtleLinePerWallUntilHovered() throws {
    let grips = PartitionWalls.layout(wallFixture(0.5), scale: 10)
    let passive = grips.map { WallVisibility.decoration($0, pointerTime: nil, scale: 10, bodyHeight: 180) }
    #expect(!passive.contains(.grip))
    #expect(passive.filter { $0 == .line }.count == 9)
    let side = try #require(grips.first { !$0.primary && $0.time == 1 })
    #expect(WallVisibility.decoration(side, pointerTime: 1, scale: 10, bodyHeight: 180) == .grip)
    #expect(WallVisibility.decoration(side, pointerTime: 20, scale: 10, bodyHeight: 180) == .hidden)
}
@Test func sharedStacksAppearOnlyNearPointerAndRespectVerticalSpace() throws {
    let grips = PartitionWalls.layout(wallFixture(1), scale: 100)
    let column = grips.filter { $0.time == 1 }
    #expect(column.count == 3)
    #expect(column.filter { WallVisibility.decoration($0, pointerTime: nil, scale: 100, bodyHeight: 160) == .grip }.count == 1)
    #expect(column.allSatisfy { WallVisibility.decoration($0, pointerTime: 1.05, scale: 100, bodyHeight: 160) == .grip })
    #expect(column.filter { WallVisibility.decoration($0, pointerTime: 1.08, scale: 100, bodyHeight: 160) == .grip }.count == 1)
    #expect(column.allSatisfy { WallVisibility.decoration($0, pointerTime: 1, scale: 100, bodyHeight: 30) != .grip })
    let visible = grips.filter { WallVisibility.decoration($0, pointerTime: 1, scale: 100, bodyHeight: 160) == .grip }
    for grip in column {
        #expect(PartitionWalls.hit(visible, time: 1, yFraction: grip.yFraction, scale: 100, height: 160) == grip)
    }
}
@Test func gripVisibilityThresholdsAndBandLabelFitUseActualPixels() {
    for (scale, expected) in [(2.99, WallDecoration.hidden), (3.0, .line), (13.99, .line), (14.0, .grip)] {
        let grips = PartitionWalls.layout(wallFixture(1), scale: scale)
        #expect(grips.filter(\.primary).allSatisfy { WallVisibility.decoration($0, pointerTime: nil, scale: scale, bodyHeight: 180) == expected })
    }
    #expect(!WallVisibility.fitsLabel(labelWidth: 64, visibleWidth: 25))
    #expect(!WallVisibility.fitsLabel(labelWidth: 64, visibleWidth: 71.9))
    #expect(WallVisibility.fitsLabel(labelWidth: 64, visibleWidth: 72))
}
@Test func scriptTagsRequireCutoffOrManualDecisionNotAutomaticMarks() {
    let pause = AudioPiece(.gap(0), .init(0, 0.2)), hole = AudioPiece(.hole(.gap(0)), .init(0.2, 0.3))
    let automatic = TokenState(marks: [.init(source: .silence, cut: true, reason: "automatic")])
    let empty = TokenState()
    for piece in [pause, hole] {
        #expect(!ScriptPresentation.shows(piece, state: automatic, pauseCutoff: 0.7, showPauses: true, showHoles: true))
        #expect(!ScriptPresentation.shows(piece, state: empty, pauseCutoff: 0.7, showPauses: true, showHoles: true))
        for decision in [ManualDecision.keep, .cut] {
            let manual = TokenState(manual: decision)
            #expect(ScriptPresentation.shows(piece, state: manual, pauseCutoff: 0.7, showPauses: true, showHoles: true))
        }
    }
    #expect(ScriptPresentation.shows(.init(.gap(0), .init(2, 2.7)), state: nil, pauseCutoff: 0.7, showPauses: true, showHoles: true))
    #expect(!ScriptPresentation.shows(.init(.gap(0), .init(2, 2.699)), state: nil, pauseCutoff: 0.7, showPauses: true, showHoles: true))
    #expect(ScriptPresentation.shows(.init(.hole(.start), .init(0, 0.4)), state: nil, pauseCutoff: 1, showPauses: true, showHoles: true))
    #expect(!ScriptPresentation.shows(.init(.hole(.start), .init(0, 0.399)), state: nil, pauseCutoff: 1, showPauses: true, showHoles: true))
}
@Test func tagOptionsAndHideCutAlsoApplyToManuallyDecidedPieces() {
    let pause = AudioPiece(.gap(0), .init(0, 2)), hole = AudioPiece(.hole(.start), .init(2, 3))
    let manual = TokenState(manual: .cut)
    #expect(!ScriptPresentation.shows(pause, state: manual, pauseCutoff: 0.7, showPauses: false, showHoles: true))
    #expect(!ScriptPresentation.shows(hole, state: manual, pauseCutoff: 0.7, showPauses: true, showHoles: false))
    for piece in [pause, hole] { #expect(!ScriptPresentation.shows(piece, state: manual, pauseCutoff: 0.7, showPauses: true, showHoles: true, showCuts: false)) }
}
@Test func adjacentPauseAndHoleTagsMergeWithoutLosingSelectionIdentities() throws {
    let pieces: [AudioPiece] = [.init(.word(0), .init(0, 1)), .init(.gap(0), .init(1, 2)), .init(.hole(.gap(0)), .init(2, 2.5)), .init(.word(1), .init(2.5, 3))]
    let items = ScriptPresentation.items(pieces: pieces, states: [:], pauseCutoff: 0.7, showPauses: true, showHoles: true)
    #expect(items.count == 3)
    guard case .tag(let tag) = items[1] else { Issue.record("Expected one merged tag"); return }
    #expect(tag.tokens == [.gap(0), .hole(.gap(0))])
    #expect(tag.duration == 1.5 && tag.hasPause && tag.hasHole)
    #expect(tag.pieces == Array(pieces[1...2]))
    let hiddenHoles = ScriptPresentation.items(pieces: pieces, states: [:], pauseCutoff: 0.7, showPauses: true, showHoles: false)
    guard case .tag(let filtered) = hiddenHoles[1] else { Issue.record("Expected pause tag"); return }
    #expect(filtered.tokens == [.gap(0)] && filtered.duration == 1)
    #expect(pieces.count == 4) // View projection never removes waveform pieces.
}
@Test func tagMergingNeverCrossesWordsEvenWhenCutWordsAreHidden() {
    let pieces: [AudioPiece] = [.init(.gap(0), .init(0, 1)), .init(.word(0), .init(1, 1.5)), .init(.hole(.word(0)), .init(1.5, 2)), .init(.word(1), .init(2, 3))]
    let items = ScriptPresentation.items(pieces: pieces, states: [.word(0): .init(manual: .cut)], pauseCutoff: 0.7, showPauses: true, showHoles: true, showCuts: false)
    #expect(items.count == 4)
    #expect(items[1] == .word(pieces[1]))
}
@Test func tinyFilteredPiecesDoNotAccumulateIntoALargeTag() {
    let pieces: [AudioPiece] = [.init(.gap(0), .init(0, 0.3)), .init(.hole(.gap(0)), .init(0.3, 0.6)), .init(.gap(1), .init(0.6, 0.9))]
    #expect(ScriptPresentation.items(pieces: pieces, states: [:], pauseCutoff: 0.7, showPauses: true, showHoles: true).isEmpty)
}
@Test func timestampsBelongToParagraphStartsIncludingLeadingTagsAndLayoutBreaks() {
    var stamp = ScriptParagraphStamp(), results: [Bool] = []
    results.append(stamp.beginContent()) // Leading tag gets the paragraph stamp.
    stamp.whitespace(" ")
    results.append(stamp.beginContent()) // First word cannot stamp again.
    stamp.whitespace("")
    results.append(stamp.beginContent())
    stamp.whitespace("\n\n"); stamp.whitespace(" ")
    results.append(stamp.beginContent()) // One stamp after all layout whitespace.
    results.append(stamp.beginContent())
    stamp.whitespace("\n") // An inside-word manual line break starts a paragraph.
    results.append(stamp.beginContent())
    #expect(results == [true, false, false, true, false, true])

}

@Test func userCopyPresentationDensityAuditIsReadOnly() async throws {
    let root = URL(fileURLWithPath: "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library")
    let id = UUID(uuidString: "0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5")!, paths = AppPaths(root: root)
    let manifestURL = paths.project(id).appendingPathComponent("project.json")
    guard FileManager.default.fileExists(atPath: manifestURL.path) else { return }
    let bytes = try Data(contentsOf: manifestURL), store = ProjectStore(paths: paths), project = try await store.inspect(id)
    let clip = try #require(project.clips.first)
    let raw = try JSONCoding.decoder().decode(ClipTranscript.self, from: await store.readArtifact(project: id, relativePath: "transcripts/\(clip.id)/transcript.json"))
    let audio = try #require(try await store.loadAudio(project: id, clip: clip))
    let alignment = try await store.loadTiming(project: id, transcript: raw, audio: audio)
    let base = TimingRefiner.effective(raw, alignment: alignment, audio: audio, edit: .init(), duration: clip.duration)
    var cache = PartitionCache()
    let pieces = cache.resolve(clip: clip.id, words: base.words, runs: audio.analysis.runs, duration: clip.duration, audio: audio, edit: project.edit).pieces
    let scale = 1360 / clip.duration, grips = PartitionWalls.layout(pieces, scale: scale)
    let visible = grips.filter { WallVisibility.decoration($0, pointerTime: nil, scale: scale, bodyHeight: 160) == .grip }
    #expect(visible.count * 10 < grips.count)
    let states = project.edit.tokens[clip.id] ?? [:]
    let beforeTags = pieces.filter { if case .word = $0.token { return false }; return $0.span.duration >= 0.06 || states[$0.token] != nil }.count
    let items = ScriptPresentation.items(pieces: pieces, states: states, pauseCutoff: project.settings.cleanup.minSilence, showPauses: true, showHoles: true)
    let afterTags = items.filter { if case .tag = $0 { return true }; return false }.count
    #expect(afterTags < beforeTags)
    #expect(items.filter { if case .word = $0 { return true }; return false }.count == raw.words.count)
    #expect(try Data(contentsOf: manifestURL) == bytes)
    print("PHASE5B_DENSITY words=\(raw.words.count) grips=\(grips.count)->\(visible.count) tags=\(beforeTags)->\(afterTags) cutoff=\(project.settings.cleanup.minSilence) manifestUnchanged=true")
}
