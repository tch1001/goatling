import Foundation
import Testing
@testable import GoatlingCore

@Test func subtitlesMapKeptWordsToOutputAndSplitAtClipBoundaries() {
    let a = fixtureClip(duration: 10), b = fixtureClip(duration: 5)
    var project = ProjectManifest(clips: [a, b]); project.edit.tokens[a.id] = [.word(1): .init(manual: .cut)]
    let transcripts = [a.id: ClipTranscript(clipID: a.id, source: a.media, words: [.init(text: "Hello", start: 1, end: 1.3), .init(text: "um", start: 2, end: 2.5), .init(text: "world!", start: 4, end: 4.5)]), b.id: ClipTranscript(clipID: b.id, source: b.media, words: [.init(text: "Next.", start: 0, end: 0.2)])]
    let map = TimelineMap(durations: [10, 5], keepRanges: [[.init(0, 2), .init(3, 10)], [.init(0, 5)]])
    let cues = SRTWriter.cues(project: project, transcripts: transcripts, map: map)
    #expect(cues.map(\.text) == ["Hello", "world!", "Next."])
    #expect(cues[1].start == 3 && cues[2].start == 9)
    #expect(cues.allSatisfy { $0.end - $0.start >= 0.699 })
    #expect(SRTWriter.render(cues).contains("00:00:03,000 --> 00:00:03,700"))
}
@Test func subtitleLimitsAndMinimumNeverOverlap() {
    let clip = fixtureClip(duration: 15), words = testWords(Array(repeating: "word", count: 40).joined(separator: " "))
    let project = ProjectManifest(clips: [clip]), map = TimelineMap(durations: [15], keepRanges: [[.init(0, 15)]])
    let cues = SRTWriter.cues(project: project, transcripts: [clip.id: .init(clipID: clip.id, source: clip.media, words: words)], map: map)
    #expect(cues.count >= 4)
    #expect(cues.allSatisfy { $0.text.split(separator: " ").count <= 12 && $0.text.count <= 84 && $0.end - $0.start <= 6 })
    #expect(zip(cues, cues.dropFirst()).allSatisfy { $0.end <= $1.start })
}
@Test func projectLockMakesSecondOpenReadOnlyAndSurvivesStalePID() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let store = ProjectStore(paths: paths), project = ProjectManifest(name: "Locked")
    try await store.save(project)
    let lock = paths.project(project.id).appendingPathComponent(".lock")
    try Data("{\"pid\":99999999}".utf8).write(to: lock)
    let first = try await store.open(project.id)
    #expect(!first.readOnly)
    let second = try await ProjectStore(paths: paths).open(project.id)
    #expect(second.readOnly && second.loaded.notice != nil)
    withExtendedLifetime(first.lease) {}
}
@Test func orphanPurgePreservesLiveArtifacts() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let clip = fixtureClip(), project = ProjectManifest(clips: [fixtureClip()]), store = ProjectStore(paths: paths)
    try await store.writeArtifact(Data("orphan".utf8), project: project.id, relativePath: "audio/\(clip.id)/analysis.json")
    try await store.writeArtifact(Data("live".utf8), project: project.id, relativePath: "audio/\(project.clips[0].id)/analysis.json")
    try await store.purgeOrphans(in: project)
    #expect(!FileManager.default.fileExists(atPath: paths.project(project.id).appendingPathComponent("audio/\(clip.id)").path))
    #expect(try await store.readArtifact(project: project.id, relativePath: "audio/\(project.clips[0].id)/analysis.json") == Data("live".utf8))
}
@Test func corruptTranscriptRequiresExplicitReplacement() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let project = UUID(), clip = UUID(), store = ProjectStore(paths: paths)
    try await store.writeArtifact(Data("{bad".utf8), project: project, relativePath: "transcripts/\(clip)/transcript.json")
    await #expect(throws: GoatlingError.self) { try await store.loadTranscript(project: project, clip: clip) }
    #expect(try await store.readArtifact(project: project, relativePath: "transcripts/\(clip)/transcript.json.corrupt") == Data("{bad".utf8))
}

@Test(.enabled(if: mediaFixturesPresent(["720p30.mp4", "hevc.mp4"]), "Optional external media fixtures are absent; set GOATLING_MEDIA.")) func relinkChecksFingerprintAndRejectsDifferentDuration() async throws {
    let root = ProcessInfo.processInfo.environment["GOATLING_MEDIA"] ?? "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media"
    let source = URL(fileURLWithPath: root).appendingPathComponent("720p30.mp4")
    let clip = try await MediaProbe().probe(source)
    let identical = try await MediaResolver().relink(clip, to: source)
    #expect(identical.sameFingerprint && identical.clip.id == clip.id)
    let different = try await MediaResolver().relink(clip, to: URL(fileURLWithPath: root).appendingPathComponent("hevc.mp4"))
    #expect(!different.sameFingerprint && different.clip.id == clip.id)
    var wrong = clip; wrong.duration += 1
    await #expect(throws: GoatlingError.self) { try await MediaResolver().relink(wrong, to: source) }
}
