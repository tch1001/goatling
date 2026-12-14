import Foundation
import Testing
@testable import GoatlingCore

@Test func silenceThresholdAndEdgeRules() {
    let runs = [SilentRun(start: 0, end: 0.3), .init(start: 1, end: 1.59), .init(start: 2, end: 2.6), .init(start: 9.7, end: 10)]
    let marks = SilenceDetector.marks(runs: runs, duration: 10, settings: .init())
    #expect(Set(marks.keys) == [.gap(0),.gap(2),.gap(3)])
    var disabled = CleanupSettings(); disabled.cutSilences = false
    #expect(SilenceDetector.marks(runs: runs, duration: 10, settings: disabled).isEmpty)
}
@Test func shortBurstsAreBridgedButFortyMillisecondsEndsRun() {
    var envelope = [UInt8](repeating: 20, count: 100)
    envelope.replaceSubrange(20..<23, with: [90,90,90])
    envelope.replaceSubrange(50..<54, with: [90,90,90,90])
    let runs = AudioAnalyzer.silentRuns(envelope: envelope, duration: 1, threshold: -50)
    #expect(runs == [.init(start: 0,end: 0.5), .init(start: 0.54,end: 1)])
}
@Test func thresholdClampsAndShortRunsAreDiscarded() {
    let low = AudioAnalyzer.summarize(envelope: [UInt8](repeating: 0, count: 100), duration: 1)
    #expect(low.analysis.thresholdDB == -55)
    let high = AudioAnalyzer.summarize(envelope: [UInt8](repeating: 90, count: 100), duration: 1)
    #expect(high.analysis.thresholdDB == -30)
    let frames = [UInt8](repeating: 0, count: 14) + [UInt8](repeating: 90, count: 20)
    #expect(AudioAnalyzer.silentRuns(envelope: frames, duration: 0.34, threshold: -50).isEmpty)
}
@Test func detectorRerunPreservesManualAndOtherMarks() {
    let clip = fixtureClip()
    var state = EditState(tokens: [clip.id: [.gap(0): .init(marks: [.init(source: .silence,cut: true,reason: "old"), .init(source: .llm,cut: false,reason: "preserve")],manual: .keep)]])
    let a = ClipAudioAnalysis(frameCount: 1000, noiseFloorDB: -60, thresholdDB: -50, runs: [.init(start: 2,end: 4)], chunks: [])
    state = DetectionRunner.run(clip: clip, analysis: a, settings: .init(), existing: state)
    #expect(state.tokens[clip.id]?[.gap(0)]?.manual == .keep)
    #expect(state.tokens[clip.id]?[.gap(0)]?.marks.count == 2)
    #expect(state.tokens[clip.id]?[.gap(0)]?.decision.isCut == false)
}
@Test func toggleReturnsToAutomatic() {
    var state = TokenState(marks: [.init(source: .silence,cut: true,reason: "silence")])
    state.toggle(); #expect(state.manual == .keep)
    state.toggle(); #expect(state.manual == nil)
}
@Test func chunkBoundariesPreferLongestSilenceAndRespectCap() {
    let chunks = AudioAnalyzer.chunkPlan(duration: 1500, runs: [.init(start: 500,end: 502),.init(start: 600,end: 610)], envelope: [])
    #expect(chunks[0].end == 605)
    #expect(chunks.last?.end == 1500)
    #expect(chunks.allSatisfy { $0.end - $0.start <= 720 })
    #expect(AudioAnalyzer.chunkPlan(duration: 0.05, runs: [], envelope: []).count == 1)
}
@Test func undoRedoIsExactAndBounded() {
    var stack = UndoStack<Int>(limit: 2)
    stack.push(1,label:"one"); stack.push(2,label:"two"); stack.push(3,label:"three")
    #expect(stack.undo(current: 4) == 3); #expect(stack.undo(current: 3) == 2)
    #expect(stack.undo(current: 2) == nil)
    #expect(stack.redo(current: 2) == 3)
    stack.push(9,label:"branch"); #expect(!stack.canRedo)
}

@Test func envelopeUsesPresentationTimestamps() {
    var accumulator = EnergyEnvelope(duration: 1)
    let samples = [Int16](repeating: 16384,count: 1600) // 0.1 s at -6 dBFS
    samples.withUnsafeBufferPointer { accumulator.append($0,at: 0.5) }
    let envelope = accumulator.finish()
    #expect(envelope.count == 100)
    #expect(envelope[10] == 0)
    #expect(envelope[50] == 94)
    #expect(envelope[70] == 0)
    let runs = AudioAnalyzer.silentRuns(envelope: envelope,duration:1,threshold:-50)
    #expect(runs.first?.end == 0.49) // 20 ms window starts rising 10 ms before the sample.
    #expect(runs.last?.start == 0.6)
}
@Test func audioArtifactsRoundTripAndDuplicateReuse() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at:paths.root) }
    let store = ProjectStore(paths:paths), clip = fixtureClip(), project = UUID()
    let result = AudioAnalyzer.summarize(envelope:[UInt8](repeating:0,count:1000),duration:10,sourceHash:clip.media.fingerprint.quickHash)
    try await store.saveAudio(result,project:project,clip:clip.id)
    #expect(try await store.loadAudio(project:project,clip:clip) == result)
    var copy = clip; copy.id = UUID()
    try await store.reuseArtifacts(project:project,from:clip.id,to:copy.id)
    #expect(try await store.loadAudio(project:project,clip:copy) == result)
    try await store.writeArtifact(Data([0]),project:project,relativePath:"audio/\(copy.id)/envelope.bin")
    #expect(try await store.loadAudio(project:project,clip:copy) == nil)
}
