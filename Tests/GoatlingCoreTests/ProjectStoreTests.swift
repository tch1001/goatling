import Foundation
import Testing
@testable import GoatlingCore

func fixtureClip(duration: Double = 10, audio: Bool = true, fps: Double = 30) -> Clip {
    .init(displayName: "fixture.mov", media: .init(path: "/missing/fixture.mov", fingerprint: .init(fileSize: 42, quickHash: "fixture")),
          video: .init(naturalWidth: 1920, naturalHeight: 1080, nominalFPS: fps), audio: audio ? .init() : nil, duration: duration)
}
func tempPaths() throws -> AppPaths {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("GoatlingTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return AppPaths(root: url)
}
@Test func atomicSaveRoundTripAndBackup() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let store = ProjectStore(paths: paths)
    var p = ProjectManifest(name: "Before", clips: [fixtureClip()])
    p.edit.tokens[p.clips[0].id] = [.gap(3): .init(manual: .keep)]
    try await store.save(p)
    #expect(try await store.load(p.id).manifest == p)
    p.name = "After"; try await store.save(p)
    #expect(try await store.load(p.id).manifest == p)
    #expect(!FileManager.default.fileExists(atPath: paths.project(p.id).appendingPathComponent("project.json.tmp").path))
    let backup = try Data(contentsOf: paths.project(p.id).appendingPathComponent("project.json.bak"))
    #expect(try JSONCoding.decoder().decode(ProjectManifest.self, from: backup).name == "Before")
    try Data("{".utf8).write(to: paths.project(p.id).appendingPathComponent("project.json"))
    let fallback = try await store.load(p.id)
    #expect(fallback.manifest.name == "Before")
    #expect(fallback.notice != nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.quarantine.path).count == 1)
    var savedAgain = fallback.manifest; savedAgain.name = "Saved again"; try await store.save(savedAgain)
}
@Test func newerSchemaIsNeverRewritten() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let store = ProjectStore(paths: paths), p = ProjectManifest()
    try await store.save(p)
    let url = paths.project(p.id).appendingPathComponent("project.json")
    let bytes = Data(#"{"schemaVersion":99}"#.utf8)
    try bytes.write(to: url)
    await #expect(throws: GoatlingError.self) { try await store.load(p.id) }
    await #expect(throws: GoatlingError.self) { try await store.save(p) }
    #expect(try Data(contentsOf: url) == bytes)
}
@Test func recoveryFromTranscriptHeaders() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let store = ProjectStore(paths: paths), p = ProjectManifest()
    try await store.save(p)
    let c = fixtureClip()
    let transcript = ClipTranscript(clipID: c.id, source: c.media, words: [.init(text: "fixture", start: 0, end: 2)])
    try await store.writeArtifact(JSONCoding.encoder().encode(transcript), project: p.id, relativePath: "transcripts/\(c.id)/transcript.json")
    try Data("{".utf8).write(to: paths.project(p.id).appendingPathComponent("project.json"))
    let result = try await store.load(p.id)
    #expect(result.manifest.clips.map(\.id) == [c.id])
    #expect(result.manifest.clips[0].media == c.media)
    #expect(result.manifest.edit.tokens.isEmpty)
}
@Test func unrecoverableProjectIsQuarantined() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let store = ProjectStore(paths: paths), p = ProjectManifest()
    try await store.save(p)
    try Data("{".utf8).write(to: paths.project(p.id).appendingPathComponent("project.json"))
    await #expect(throws: GoatlingError.self) { try await store.load(p.id) }
    #expect(!FileManager.default.fileExists(atPath: paths.project(p.id).path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.quarantine.path).count == 1)
}
@Test func settingsDefaultsAndExplicitAuto() throws {
    #expect(try JSONCoding.decoder().decode(AppSettings.self, from: Data("{}".utf8)).transcriptionLanguage == "en")
    #expect(try JSONCoding.decoder().decode(AppSettings.self, from: Data(#"{"transcriptionLanguage":null}"#.utf8)).transcriptionLanguage == nil)
    #expect(try JSONCoding.decoder().decode(CleanupSettings.self, from: Data("{}".utf8)).minSilence == 0.6)
}
@Test func editJSONUsesObjectKeys() throws {
    let id = UUID()
    let edit = EditState(tokens: [id: [.gap(2): .init(manual: .keep)]])
    let data = try JSONCoding.encoder().encode(edit)
    let json = String(decoding: data, as: UTF8.self)
    #expect(json.contains("\"g2\""))
    #expect(try JSONCoding.decoder().decode(EditState.self, from: data) == edit)
}
@Test func timelineOriginalMultiClip() {
    let map = TimelineMap(durations: [2,0,3], keepRanges: [[.init(0,2)],[],[.init(0,3)]])
    #expect(map.outputDuration == 5)
    #expect(map.source(forOutput: 2).clip == 2)
    #expect(map.source(forJoined: 4).t == 2)
    #expect(map.joined(forSource: 1, clip: 2) == 3)
}
