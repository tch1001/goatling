import Foundation
import Testing
@testable import GoatlingCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["GOATLING_EDITOR_BENCHMARK"] == "1", "Opt-in release benchmark on external user-copy artifacts.")) func editorPerformanceOnUserCopy() async throws {
    let root = URL(fileURLWithPath: "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library")
    let id = UUID(uuidString: "0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5")!
    let paths = AppPaths(root: root), store = ProjectStore(paths: paths)
    guard FileManager.default.fileExists(atPath: paths.project(id).appendingPathComponent("project.json").path) else { return }
    let originalManifest = try Data(contentsOf: paths.project(id).appendingPathComponent("project.json"))
    let project = try await store.inspect(id), clip = try #require(project.clips.first)
    let raw = try JSONCoding.decoder().decode(ClipTranscript.self, from: await store.readArtifact(project: id, relativePath: "transcripts/\(clip.id)/transcript.json"))
    let audio = try #require(try await store.loadAudio(project: id, clip: clip))
    let alignment = try await store.loadTiming(project: id, transcript: raw, audio: audio)
    let transcript = TimingRefiner.effective(raw, alignment: alignment, audio: audio, edit: project.edit, duration: clip.duration)
    let runs = Partition.effectiveRuns(audio.analysis.runs, clip: clip.id, edit: project.edit)
    var count = 0
    func measure(_ name: String, _ work: () -> Void) {
        var samples: [Double] = []
        for _ in 0..<100 { let began = ContinuousClock.now; work(); let d = began.duration(to: .now).components; samples.append(Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15) }
        samples.sort(); print(String(format: "EDITOR_PERF %@ words=%d median=%.4fms p95=%.4fms", name, raw.words.count, samples[50], samples[95]))
    }
    // Baseline was recorded before implementation; these measure the current hot paths.
    var cache = PartitionCache()
    cache.resolve(clip: clip.id, words: transcript.words, runs: runs, duration: clip.duration, audio: audio, edit: project.edit)
    let cached = cache.value
    let groups = RetakeDetector.detect(words: transcript.words, runs: runs, settings: project.settings.cleanup).groups
    var later: [Int: Double] = [:]
    for group in groups { if let last = group.takes.last?.first { for i in group.takes.dropLast().flatMap({ $0 }) { later[i] = transcript.words[last].start } } }
    measure("phase5-hover-1000-lookups") {
        for i in 0..<1000 { count += cached.piece(at: Double(i % 469)) == nil ? 0 : 1; count += later[i % 635] == nil ? 0 : 1 }
    }
    measure("phase5-cache-hit") { count += cache.resolve(clip: clip.id, words: transcript.words, runs: runs, duration: clip.duration, audio: audio, edit: project.edit).pieces.count }
    var tick = 0
    measure("phase5-drag-partition-and-grips") {
        var edit = project.edit; tick += 1
        let i = min(100, transcript.words.count - 1), word = transcript.words[i]
        edit.wordTimings[clip.id, default: [:]][i] = .init(word.start, word.end - Double(tick % 2) * 0.005)
        let value = cache.resolve(clip: clip.id, words: transcript.words, runs: runs, duration: clip.duration, audio: audio, edit: edit)
        count += PartitionWalls.layout(value.pieces, scale: 100).count
    }
    #expect(cached.words.count == raw.words.count)
    #expect(zip(cached.pieces, cached.pieces.dropFirst()).allSatisfy { abs($0.span.end - $1.span.start) < 1e-9 })
    var displayed = transcript; displayed.words = cached.words
    let originalPlan = CutPlanner.plan(project, audio: [clip.id: audio], transcripts: [clip.id: transcript])
    let displayedPlan = CutPlanner.plan(project, audio: [clip.id: audio], transcripts: [clip.id: displayed])
    #expect(originalPlan == displayedPlan)
    let map = TimelineMap(durations: project.clips.map(\.duration), keepRanges: originalPlan)
    #expect(SRTWriter.cues(project: project, transcripts: [clip.id: transcript], map: map, audio: [clip.id: audio]) == SRTWriter.cues(project: project, transcripts: [clip.id: displayed], map: map, audio: [clip.id: audio]))
    #expect(try Data(contentsOf: paths.project(id).appendingPathComponent("project.json")) == originalManifest)
    #expect(count > 0)
}
