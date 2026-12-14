import Foundation
import AVFoundation
import GoatlingCore

/// These commands never construct KeyStore/HTTPClient, rerun detectors or save the manifest.
/// --refine writes only a derived timing cache; project-export uses the existing decisions.
enum HeadlessTiming {
    static func run(command: String, arguments: [String]) async throws {
        var args = arguments
        func option(_ name: String) -> String? {
            guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
            let value = args[index + 1]; args.removeSubrange(index...index + 1); return value
        }
        func flag(_ name: String) -> Bool { guard let index = args.firstIndex(of: name) else { return false }; args.remove(at: index); return true }
        guard let root = option("--root"), let rawID = option("--project"), let id = UUID(uuidString: rawID) else {
            throw GoatlingError.invalid("\(command) --root <scratch-library> --project <UUID> [--refine [--install-assets] [--force]] [--out <mp4> --srt --overwrite | --no-export]")
        }
        let destination = option("--out").map { URL(fileURLWithPath: $0) }
        let refine = flag("--refine"), install = flag("--install-assets"), force = flag("--force")
        let noExport = flag("--no-export"), overwrite = flag("--overwrite"), srt = flag("--srt")
        guard args.isEmpty, (!install && !force) || refine else { throw GoatlingError.invalid("Unexpected arguments or --install-assets/--force without --refine.") }
        let paths = AppPaths(root: URL(fileURLWithPath: root)), store = ProjectStore(paths: paths)
        let manifestURL = paths.project(id).appendingPathComponent("project.json")
        let originalBytes = try Data(contentsOf: manifestURL), project = try await store.inspect(id)
        var audio: [UUID: AnalyzedAudio] = [:], transcripts: [UUID: ClipTranscript] = [:]
        struct ClipReport: Encodable {
            let clipID: UUID; let engine: String; let cacheHit: Bool
            let quality: TimingQuality; let manualTimingOverrides: Int; let notice: String?
        }
        var reports: [ClipReport] = []
        for clip in project.clips {
            if command == "project-export" {
                let resolution = MediaResolver().resolve(clip.media)
                guard !resolution.missing, !resolution.changed else { throw GoatlingError.missingMedia(clip.displayName) }
            }
            guard let analyzed = try await store.loadAudio(project: id, clip: clip) else {
                if clip.audio != nil { throw GoatlingError.invalid("Analyze clip \(clip.id) in the app first; timing checks require a cached energy envelope.") }
                continue
            }
            audio[clip.id] = analyzed
            guard let data = try? await store.readArtifact(project: id, relativePath: "transcripts/\(clip.id)/transcript.json") else { continue }
            let raw = try JSONCoding.decoder().decode(ClipTranscript.self, from: data)
            let cached = try await store.loadTiming(project: id, transcript: raw, audio: analyzed)
            let alignment: TimingAlignment
            if refine {
                alignment = try await SpeechTimingService().refine(clip: clip, transcript: raw, audio: analyzed, project: id, store: store, allowInstall: install, requestAuthorization: true, force: force) { fraction, detail in
                    FileHandle.standardError.write(Data(String(format: "%@ %.0f%%\n", detail, fraction * 100).utf8))
                }
            } else {
                alignment = cached ?? TimingRefiner.refine(transcript: raw, recognized: [], audio: analyzed, duration: clip.duration,
                    notice: "No on-device timing cache. Energy-only estimate; run --refine outside the sandbox for Speech alignment.")
            }
            transcripts[clip.id] = TimingRefiner.effective(raw, alignment: alignment, audio: analyzed, edit: project.edit, duration: clip.duration)
            reports.append(.init(clipID: clip.id, engine: alignment.engine, cacheHit: cached != nil && !force && (!refine || cached?.engine == "apple-speech"), quality: alignment.quality, manualTimingOverrides: project.edit.wordTimings[clip.id]?.count ?? 0, notice: alignment.notice))
        }
        let countManual = project.edit.tokens.values.flatMap(\.values).filter { $0.manual != nil }.count
        let ranges = CutPlanner.plan(project, audio: audio, transcripts: transcripts)
        let map = TimelineMap(durations: project.clips.map(\.duration), keepRanges: ranges, crossfadeDuration: project.settings.cleanup.smoothJumpCuts ? SmoothCompositionBuilder.fadeDuration(clips: project.clips) : 0)
        struct Boundary: Encodable { let clip: UUID; let sourceResume: Double; let outputResume: Double }
        let boundaries = map.segments.dropFirst().map { Boundary(clip: project.clips[$0.clipIndex].id, sourceResume: $0.srcStart, outputResume: $0.outStart) }
        var receipt: ExportReceipt?, compositionDuration: Double?
        if command == "project-export" {
            let built = try await Exporter().prepare(project: project, audio: audio, transcripts: transcripts)
            compositionDuration = built.composition.duration.seconds
            if !noExport {
                guard let destination else { throw GoatlingError.invalid("project-export requires --out <mp4> or --no-export.") }
                var settings = project.settings.export; settings.container = .mp4; settings.preset = .h264Source; settings.writeSRT = srt
                let subtitles = SRTWriter.render(SRTWriter.cues(project: project, transcripts: transcripts, map: built.map, audio: audio))
                receipt = try await Exporter().export(built, clips: project.clips, settings: settings, to: destination, overwrite: overwrite, subtitles: subtitles) { fraction, detail in
                    FileHandle.standardError.write(Data(String(format: "%@ %.0f%%\n", detail, fraction * 100).utf8))
                }
            }
        }
        let unchanged = try Data(contentsOf: manifestURL) == originalBytes
        guard unchanged else { throw GoatlingError.invalid("Project changed during check. Close the development window and retry for a stable comparison.") }
        struct Report: Encodable {
            let projectID: UUID; let wordCount: Int; let manualOverrides: Int; let manifestUnchanged: Bool
            let clips: [ClipReport]; let requests: Int; let expectedDuration: Double; let actualDuration: Double?
            let compositionDuration: Double?; let output: String?; let bytes: Int64?; let boundaries: [Boundary]
        }
        try Headless.printJSON(Report(projectID: id, wordCount: transcripts.values.reduce(0) { $0 + $1.words.count }, manualOverrides: countManual,
            manifestUnchanged: unchanged, clips: reports, requests: 0, expectedDuration: map.outputDuration,
            actualDuration: receipt?.actualDuration, compositionDuration: compositionDuration, output: receipt?.destination.path, bytes: receipt?.bytes, boundaries: boundaries))
    }
}
