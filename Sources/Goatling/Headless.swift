import Foundation
import AVFoundation
import GoatlingCore

enum Headless {
    static func run(_ arguments: [String]) async throws {
        guard let command = arguments.first else { throw GoatlingError.invalid(usage) }
        var args = Array(arguments.dropFirst())
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            let value = args[i + 1]; args.removeSubrange(i...i+1); return value
        }
        switch command {
        case "timing-quality", "project-export":
            try await HeadlessTiming.run(command: command, arguments: args)
        case "e2e", "cancel-export", "export-check":
            try await HeadlessExport.run(command: command, arguments: args)
        case "assembly-check":
            guard let root = option("--root"), let rawID = option("--project"), let id = UUID(uuidString: rawID) else { throw GoatlingError.invalid("assembly-check --root <library> --project <UUID>") }
            let store = ProjectStore(paths: AppPaths(root: URL(fileURLWithPath: root)))
            let project = try await store.inspect(id)
            struct Cache: Decodable { var chunks: [ChunkResponse] }
            struct Check: Encodable { var clip: UUID; var previousWords: Int; var assembledWords: Int; var metadata: TranscriptAssemblyMetadata?; var allWordsAccountedFor: Bool; var positiveTimings: Bool }
            var checks: [Check] = []
            for clip in project.clips {
                guard let audio = try await store.loadAudio(project: id, clip: clip) else { continue }
                var chunks: [ChunkResponse] = []
                for plan in audio.analysis.chunks {
                    let data = try await store.readArtifact(project: id, relativePath: "transcripts/\(clip.id)/chunk-\(String(format: "%03d", plan.index)).json")
                    chunks += try JSONCoding.decoder().decode(Cache.self, from: data).chunks
                }
                let data = try await store.readArtifact(project: id, relativePath: "transcripts/\(clip.id)/transcript.json")
                let previous = try JSONCoding.decoder().decode(ClipTranscript.self, from: data)
                let result = TranscriptAssembler.assemble(clip: clip, chunks: chunks, runs: audio.analysis.runs, params: previous.params).transcript
                checks.append(.init(clip: clip.id, previousWords: previous.words.count, assembledWords: result.words.count, metadata: result.assembly,
                    allWordsAccountedFor: result.assembly.map { $0.inputWords - $0.removedWords == result.words.count } ?? false,
                    positiveTimings: result.words.allSatisfy { $0.end > $0.start }))
            }
            try printJSON(checks)
        case "selftest": print(#"{"milestone":"M0","swiftLanguageMode":6,"headless":true}"#)
        case "probe":
            guard !args.isEmpty else { throw GoatlingError.invalid(usage) }
            var clips: [Clip] = []
            for path in args { clips.append(try await MediaProbe().probe(URL(fileURLWithPath: path))) }
            try printJSON(clips)
        case "project-roundtrip":
            guard let root = option("--root"), !args.isEmpty else { throw GoatlingError.invalid(usage) }
            let paths = AppPaths(root: URL(fileURLWithPath: root))
            let store = ProjectStore(paths: paths)
            var p = ProjectManifest(name: "Headless round trip")
            p = try await ProjectImporter().add(args.map { URL(fileURLWithPath: $0) }, to: p, store: store)
            p.clips.reverse()
            try await store.save(p)
            var settings = AppSettings(); settings.lastProjectID = p.id
            try await SettingsStore(paths: paths).save(settings)
            let reopenedID = try await SettingsStore(paths: paths).load().lastProjectID
            guard reopenedID == p.id else { throw GoatlingError.invalid("Last project was not persisted") }
            let loaded = try await ProjectStore(paths: paths).load(p.id).manifest
            guard loaded == p else { throw GoatlingError.invalid("Project round trip mismatch") }
            let built = try await CompositionBuilder().build(clips: loaded.clips)
            guard abs(built.composition.duration.seconds - built.map.outputDuration) < 0.001 else { throw GoatlingError.invalid("Joined duration mismatch") }
            struct Summary: Encodable {
                var projectID: UUID; var clipCount: Int; var identical: Bool
                var expectedDuration: Double; var compositionDuration: Double; var mixed: Bool
                var order: [String]
            }
            try printJSON(Summary(projectID: p.id, clipCount: p.clips.count, identical: true,
                                  expectedDuration: built.map.outputDuration, compositionDuration: built.composition.duration.seconds,
                                  mixed: built.videoComposition != nil, order: p.clips.map(\.displayName)))
        case "composition-check":
            guard !args.isEmpty else { throw GoatlingError.invalid(usage) }
            var clips: [Clip] = []
            for path in args { clips.append(try await MediaProbe().probe(URL(fileURLWithPath:path))) }
            let ranges = clips.map { clip in (0..<500).map { i in
                let start = Double(i) * clip.duration / 500
                return TimeSpan(start,start + clip.duration / 1000)
            } }
            let begin = Date()
            let built = try await CompositionBuilder().build(clips: clips, keepRanges:ranges,mode:.cut)
            let ms = Date().timeIntervalSince(begin) * 1000
            let warmStart = Date()
            _ = try await CompositionBuilder().build(clips: clips, keepRanges:ranges,mode:.cut)
            let warmMS = Date().timeIntervalSince(warmStart) * 1000
            var ramps = 0
            if let parameters = built.audioMix?.inputParameters.first {
                for segment in built.map.segments.dropFirst() {
                    var start:Float = 0, end:Float = 0, range = CMTimeRange.zero
                    let found = parameters.getVolumeRamp(for: CMTime(seconds:segment.outStart + 0.001,preferredTimescale:600_000), startVolume:&start,endVolume:&end,timeRange:&range)
                    guard found, start == 0, end == 1, range.duration.seconds <= 0.00801 else { throw GoatlingError.invalid("Missing de-click ramp") }
                    ramps += 1
                    let outgoing = parameters.getVolumeRamp(for: CMTime(seconds:segment.outStart - 0.001,preferredTimescale:600_000), startVolume:&start,endVolume:&end,timeRange:&range)
                    guard outgoing, start == 1, end == 0, range.duration.seconds <= 0.00801 else { throw GoatlingError.invalid("Missing fade-out ramp") }
                    ramps += 1
                }
            }
            struct Summary:Encodable { var segments:Int; var buildMS:Double; var warmBuildMS:Double; var ramps:Int; var expectedDuration:Double; var compositionDuration:Double; var mixed:Bool }
            try printJSON(Summary(segments:built.map.segments.count,buildMS:ms,warmBuildMS:warmMS,ramps:ramps,expectedDuration:built.map.outputDuration,compositionDuration:built.composition.duration.seconds,mixed:built.videoComposition != nil))
        case "analyze", "m2-check":
            guard let path = args.first else { throw GoatlingError.invalid(usage) }
            let root = option("--root") ?? FileManager.default.temporaryDirectory.appendingPathComponent("Goatling-headless-\(UUID().uuidString)").path
            let store = ProjectStore(paths: AppPaths(root: URL(fileURLWithPath: root)))
            let clip = try await MediaProbe().probe(URL(fileURLWithPath: path))
            var project = ProjectManifest(name: "Offline analysis", clips: [clip])
            let begin = Date()
            let audio = try await ClipPipeline().analyze(clip: clip, project: project.id, store: store, threshold: nil)
            let analysisSeconds = Date().timeIntervalSince(begin)
            project.edit = DetectionRunner.run(clip: clip, analysis: audio.analysis, settings: project.settings.cleanup, existing: project.edit)
            let ranges = CutPlanner.plan(project, audio: [clip.id: audio])
            let buildStart = Date()
            let built = try await CompositionBuilder().build(clips: project.clips, keepRanges: ranges, mode: .cut)
            let buildMS = Date().timeIntervalSince(buildStart) * 1000
            var undoRedo = false, persisted = false, toggleMS = 0.0
            if command == "m2-check" {
                guard let token = project.edit.tokens[clip.id]?.first(where: { $0.value.decision.isCut })?.key else { throw GoatlingError.invalid("No silence cut found to toggle") }
                var stack = UndoStack<EditSnapshot>()
                let before = EditSnapshot(clips: project.clips, edit: project.edit)
                stack.push(before,label:"Toggle gap")
                let toggleStart = Date()
                project.edit.tokens[clip.id]?[token]?.toggle()
                project.edit = DetectionRunner.run(clip: clip, analysis: audio.analysis, settings: project.settings.cleanup, existing: project.edit)
                let toggled = EditSnapshot(clips: project.clips, edit: project.edit)
                _ = try await CompositionBuilder().build(clips: project.clips, keepRanges: CutPlanner.plan(project, audio: [clip.id: audio]), mode: .cut)
                toggleMS = Date().timeIntervalSince(toggleStart) * 1000
                guard stack.undo(current: toggled) == before, stack.redo(current: before) == toggled else { throw GoatlingError.invalid("Undo/redo failed") }
                undoRedo = true
                try await store.save(project)
                persisted = try await ProjectStore(paths: AppPaths(root: URL(fileURLWithPath: root))).load(project.id).manifest == project
                guard persisted else { throw GoatlingError.invalid("Manual decision was not persisted") }
            }
            // 500 keep segments in the same source exercise composition construction cost.
            let benchmarkRanges = (0..<500).map { i in
                let start = Double(i) * clip.duration / 500
                return TimeSpan(start, start + clip.duration / 1000)
            }
            let benchmarkStart = Date()
            _ = try await CompositionBuilder().build(clips: [clip], keepRanges: [benchmarkRanges], mode: .cut)
            let benchmarkMS = Date().timeIntervalSince(benchmarkStart) * 1000
            struct Summary: Encodable {
                var silentRuns: Int; var cutCount: Int; var expectedDuration: Double; var originalDuration: Double
                var noiseFloorDB: Double; var thresholdDB: Double; var analysisSeconds: Double; var buildMS: Double
                var build500MS: Double; var toggleBuildMS: Double; var undoRedo: Bool; var persisted: Bool; var hasAudioMix: Bool
                var cutPoints: [Double]
            }
            try printJSON(Summary(silentRuns: audio.analysis.runs.count, cutCount: max(0, ranges[0].count - 1),
                expectedDuration: built.map.outputDuration, originalDuration: clip.duration, noiseFloorDB: audio.analysis.noiseFloorDB,
                thresholdDB: audio.analysis.thresholdDB, analysisSeconds: analysisSeconds, buildMS: buildMS,
                build500MS: benchmarkMS, toggleBuildMS: toggleMS, undoRedo: undoRedo, persisted: persisted, hasAudioMix: built.audioMix != nil,
                cutPoints: Array(built.map.segments.dropFirst().prefix(5).map(\.outStart))))
        default: throw GoatlingError.invalid(usage)
        }
    }
    static let usage = """
    Goatling --headless probe <video>…
      project-roundtrip <videos> --root <scratch-dir>
      analyze <video> | m2-check <video> [--root <scratch-dir>] | composition-check <videos>
      e2e <videos> --out <file.mp4|file.mov> [--no-transcribe] [--llm|--no-llm] [--language en|auto] [--model claude-haiku-5-5] [--srt] [--resume --root <dir>] [--no-export] [--preset h264Source|hevcSource|h2641080|h264720] [--overwrite] [--original] [--stall-seconds 60]
      cancel-export <videos> --no-transcribe --out <new-file.mp4> [--cancel-at 0.5]
      export-check <videos> --out <file.mp4|file.mov>
    Export commands accept --root <scratch-dir>, --container mp4|mov and --no-llm.
    """

    static func printJSON<T: Encodable>(_ value: T) throws { print(String(decoding: try JSONCoding.encoder().encode(value), as: UTF8.self)) }
}
