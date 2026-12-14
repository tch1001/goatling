import Foundation
import AVFoundation
import GoatlingCore

private struct ExportArguments: Sendable {
    var paths: [URL] = []
    var destination: URL
    var root: URL
    var settings: ExportSettings
    var original: Bool
    var overwrite: Bool
    var cancelAt: Double
    var noTranscribe: Bool
    var llm: Bool
    var resume: Bool
    var noExport: Bool
    var language: String?
    var model: String
    var smooth: Bool
    var omitAudioMix: Bool
    var stallSeconds: Double

    static func parse(_ args: [String], command: String) throws -> ExportArguments {
        var paths: [URL] = [], output: String?, root: String?, container: Container?
        var preset: Preset = .h264Source, noTranscribe = false, original = false, overwrite = false, cancelAt = 0.5
        var llm = false, resume = false, noExport = false, srt = false
        var smooth = false
        var omitAudioMix = false
        var language: String? = "en", model = "claude-haiku-5-5", stallSeconds = 60.0
        var i = 0
        func file(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL }
        while i < args.count {
            let arg = args[i]
            func value() throws -> String {
                guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { throw GoatlingError.invalid("Missing value for \(arg).") }
                i += 1; return args[i]
            }
            switch arg {
            case "--no-transcribe": noTranscribe = true
            case "--no-llm": llm = false
            case "--llm": llm = true
            case "--resume": resume = true
            case "--smooth": smooth = true
            case "--without-audio-mix": omitAudioMix = true
            case "--no-export": noExport = true
            case "--srt": srt = true
            case "--language": let code = try value(); language = code.lowercased() == "auto" ? nil : code
            case "--model": model = try value()
            case "--stall-seconds":
                guard let number = Double(try value()), number > 0, number.isFinite else { throw GoatlingError.invalid("Stall seconds must be positive.") }; stallSeconds = number
            case "--original": original = true
            case "--overwrite": overwrite = true
            case "--out": output = try value()
            case "--root": root = try value()
            case "--container":
                guard let parsed = Container(rawValue: try value()) else { throw GoatlingError.invalid("Container must be mp4 or mov.") }
                container = parsed
            case "--preset":
                guard let parsed = Preset(rawValue: try value()) else { throw GoatlingError.invalid("Preset must be h264Source, hevcSource, h2641080 or h264720.") }
                preset = parsed
            case "--cancel-at":
                guard command == "cancel-export", let number = Double(try value()), number > 0, number < 1 else {
                    throw GoatlingError.invalid("--cancel-at requires cancel-export and a fraction strictly between 0 and 1.")
                }
                cancelAt = number
            case "--": paths.append(contentsOf: args.dropFirst(i + 1).map(file)); i = args.count
            default:
                guard !arg.hasPrefix("--") else { throw GoatlingError.invalid("Unknown option: \(arg)") }
                paths.append(file(arg))
            }
            i += 1
        }
        guard let output, !paths.isEmpty else { throw GoatlingError.invalid(Headless.usage) }
        let destination = file(output)
        let format = container ?? (destination.pathExtension.lowercased() == "mov" ? .mov : .mp4)
        guard destination.pathExtension.lowercased() == format.rawValue else {
            throw GoatlingError.invalid("Use a .\(format.rawValue) destination for the selected container.")
        }
        if command == "cancel-export", overwrite { throw GoatlingError.invalid("The cancellation check requires a new destination; omit --overwrite.") }
        var settings = ExportSettings(); settings.container = format; settings.preset = preset; settings.writeSRT = srt
        return .init(paths: paths, destination: destination,
                     root: root.map(file) ?? FileManager.default.temporaryDirectory.appendingPathComponent("Goatling-e2e-\(UUID().uuidString)"),
                     settings: settings, original: original, overwrite: overwrite, cancelAt: cancelAt, noTranscribe: noTranscribe, llm: llm, resume: resume, noExport: noExport, language: language, model: model, smooth: smooth, omitAudioMix: omitAudioMix, stallSeconds: stallSeconds)
    }
}

enum HeadlessExport {
    static func run(command: String, arguments: [String]) async throws {
        let options = try ExportArguments.parse(arguments, command: command)
        let fm = FileManager.default
        if command != "export-check", !options.overwrite, fm.fileExists(atPath: options.destination.path) {
            throw GoatlingError.invalid("Destination exists; use a new path or --overwrite.")
        }
        let store = ProjectStore(paths: AppPaths(root: options.root))
        var project = ProjectManifest(name: "Headless verification")
        var resumed = false
        if options.resume {
            for id in try await store.list() {
                if let existing = try? await store.inspect(id), existing.clips.map({ URL(fileURLWithPath: $0.media.path).standardizedFileURL }) == options.paths {
                    project = existing; resumed = true; break
                }
            }
        }
        if !resumed { project = try await ProjectImporter().add(options.paths, to: project, store: store); try await store.save(project) }
        let access = try await store.open(project.id)
        guard !access.readOnly else { throw GoatlingError.invalid("Verification project is open in another instance.") }
        defer { withExtendedLifetime(access.lease) {} }
        let http = HTTPClient(metrics: RequestMetrics())
        // Use one client for both providers so the JSON receipt reports actual requests.
        var transcripts: [UUID: ClipTranscript] = [:], llmWarnings: [String] = []
        for clip in project.clips {
            let resolved = MediaResolver().resolve(clip.media)
            guard !resolved.missing, !resolved.changed else { throw GoatlingError.invalid("Source missing or changed: \(clip.displayName). Relink before resuming.") }
            if let transcript = try await store.loadTranscript(project: project.id, clip: clip.id) { transcripts[clip.id] = transcript }
        }
        project.settings.language = options.language.map(LanguageChoice.code) ?? .auto
        let originalMap = TimelineMap(durations: project.clips.map(\.duration), keepRanges: project.clips.map { [.init(0,$0.duration)] })
        try ExportPreflight.validate(destination: options.destination, clips: project.clips, map: originalMap)
        var audio: [UUID: AnalyzedAudio] = [:]
        let analysisStart = Date()
        if !options.original, command != "export-check" {
            for clip in project.clips where clip.audio != nil {
                let result = try await ClipPipeline().analyze(clip: clip, project: project.id, store: store, threshold: project.settings.cleanup.silenceThresholdDB)
                audio[clip.id] = result
                if !options.noTranscribe {
                    let key: String
                    if let cached = transcripts[clip.id] {
                        await http.metrics.hit("transcript"); transcripts[clip.id] = cached
                    } else {
                        key = try await credential(.openai)
                        let transcript = try await ClipPipeline().transcribe(clip: clip, project: project.id, store: store, audio: result, language: options.language, key: key, client: WhisperClient(http: http), progress: { fraction, detail in stderr(String(format: "%@ %.0f%%", detail, fraction * 100)) })
                        transcripts[clip.id] = transcript
                        if let i = project.clips.firstIndex(where: { $0.id == clip.id }) { project.clips[i].transcription = transcript.params }
                    }
                }
                project.edit = DetectionRunner.run(clip: clip, analysis: result.analysis, transcript: transcripts[clip.id], settings: project.settings.cleanup, existing: project.edit)
                if options.llm, let transcript = transcripts[clip.id], !transcript.words.isEmpty {
                    do {
                        let llm = try await LLMAnalyzer(client: AnthropicClient(http: http)).analyze(transcript: transcript, runs: result.analysis.runs, edit: project.edit, model: options.model, key: credential(.anthropic), project: project.id, store: store)
                        project.edit = llm.applying(to: project.edit, clip: clip.id)
                        project.edit = RetakeReconciler.project(project, audio: audio, transcripts: transcripts)
                        llmWarnings += llm.warnings
                    } catch { llmWarnings.append(error.localizedDescription) } // Local edits and export remain usable.
                }
                try await store.save(project)
            }
        }
        let analysisSeconds = Date().timeIntervalSince(analysisStart)
        project.settings.cleanup.smoothJumpCuts = options.smooth
        project.settings.export = options.settings
        try await store.save(project)
        // Resolve derived timing in the same way as ProjectSession; cached Whisper text stays immutable.
        for clip in project.clips {
            if let raw = transcripts[clip.id], let analyzed = audio[clip.id] {
                let timing = try await store.loadTiming(project: project.id, transcript: raw, audio: analyzed)
                transcripts[clip.id] = TimingRefiner.effective(raw, alignment: timing, audio: analyzed, edit: project.edit, duration: clip.duration)
            }
        }
        let buildStart = Date()
        let built = options.original || command == "export-check"
            ? try await CompositionBuilder().build(clips: project.clips, canvas: project.settings.canvas, mode: .original)
            : try await Exporter().prepare(project: project, audio: audio, transcripts: transcripts)
        let buildMS = Date().timeIntervalSince(buildStart) * 1000
        let space = ExportPreflight.check(destination: options.destination, clips: project.clips, map: built.map)
        if space.isLow { stderr("Warning: low disk space; estimated \(space.estimatedBytes) bytes, available \(space.availableBytes ?? 0).") }
        if command == "export-check" {
            let compatible = try await Exporter().compatiblePresets(for: built, container: options.settings.container)
            struct Check: Encodable {
                let clipCount: Int; let expectedDuration: Double; let compositionDuration: Double
                let mixed: Bool; let compatiblePresets: [Preset]; let disk: DiskPreflight
                let audioTrackCount: Int
            }
            let tracks = try await built.composition.loadTracks(withMediaType: .audio)
            try Headless.printJSON(Check(clipCount: project.clips.count, expectedDuration: built.map.outputDuration,
                                        compositionDuration: built.composition.duration.seconds, mixed: built.videoComposition != nil,
                                        compatiblePresets: compatible, disk: space, audioTrackCount: tracks.count))
            return
        }
        let clips = project.clips
        if command == "cancel-export" {
            try await checkCancellation(built: built, clips: clips, options: options)
            return
        }
        let subtitles = SRTWriter.render(SRTWriter.cues(project: project, transcripts: transcripts, map: built.map, audio: audio))
        let receipt: ExportReceipt
        if options.noExport {
            receipt = .init(destination: options.destination, expectedDuration: built.map.outputDuration, actualDuration: 0, bytes: 0)
        } else {
        receipt = try await Exporter().export(built, clips: clips, settings: options.settings,
                                                  to: options.destination, overwrite: options.overwrite, stallTimeout: options.stallSeconds, omitAudioMix: options.omitAudioMix, subtitles: subtitles) { fraction, detail in
            stderr(String(format:"%@ %.0f%%",detail,fraction * 100))
        }
        }
        struct Summary: Encodable {
            let projectID: UUID; let assembly: [TranscriptAssemblyMetadata]; let wordCount: Int; let languageSent: String; let requests: [String: Int]; let cacheHits: [String: Int]; let cutsBySource: [String: Int]; let llmWarnings: [String]; let exported: Bool
            let silentRuns: Int; let cutCount: Int; let expectedDuration: Double; let actualDuration: Double
            let originalDuration: Double; let durationWithinTolerance: Bool; let output: String
            let bytes: Int64; let clipCount: Int; let mixed: Bool; let analysisSeconds: Double; let buildMS: Double
            let container: Container; let preset: Preset; let disk: DiskPreflight
            let cutPoints: [Double]
        }
        let ranges = options.original ? project.clips.map { [TimeSpan(0,$0.duration)] } : CutPlanner.plan(project, audio: audio, transcripts: transcripts)
        var cuts = 0
        for (i, clip) in clips.enumerated() {
            var cursor = 0.0
            for range in ranges[i] { if range.start > cursor + 1e-8 { cuts += 1 }; cursor = range.end }
            if clip.duration > cursor + 1e-8 { cuts += 1 }
        }
        var bySource: [String: Int] = [:]
        for state in project.edit.tokens.values.flatMap({ $0.values }) where state.decision.isCut {
            if let source = state.decision.source { bySource[source.rawValue, default: 0] += 1 }
        }
        try Headless.printJSON(Summary(projectID: project.id, assembly: transcripts.values.compactMap(\.assembly), wordCount: transcripts.values.reduce(0) { $0 + $1.words.count }, languageSent: (await http.metrics.counts["api.openai.com"] ?? 0) > 0 ? (options.language ?? "Auto (omitted)") : "none (no requests)", requests: await http.metrics.counts, cacheHits: await http.metrics.cacheHits, cutsBySource: bySource, llmWarnings: llmWarnings, exported: !options.noExport, silentRuns: audio.values.reduce(0) { $0 + $1.analysis.runs.count }, cutCount: cuts,
            expectedDuration: receipt.expectedDuration, actualDuration: receipt.actualDuration, originalDuration: built.map.joinedDuration,
            durationWithinTolerance: !options.noExport && abs(receipt.actualDuration - receipt.expectedDuration) <= 0.1, output: options.destination.path,
            bytes: receipt.bytes, clipCount: clips.count, mixed: built.videoComposition != nil, analysisSeconds: analysisSeconds, buildMS: buildMS,
            container: options.settings.container, preset: options.settings.preset, disk: space,
            cutPoints: Array(built.map.segments.dropFirst().prefix(5).map(\.outStart))))
    }
    private static func checkCancellation(built: BuiltComposition, clips: [Clip], options: ExportArguments) async throws {
        let updates = AsyncStream<Double>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let work = Task {
            try await Exporter().export(built, clips: clips, settings: options.settings, to: options.destination, stallTimeout: options.stallSeconds) { fraction, detail in
                stderr(String(format:"%@ %.0f%%",detail,fraction * 100))
                updates.continuation.yield(fraction)
            }
        }
        let monitor = Task<Double?, Never> {
            for await fraction in updates.stream {
                // 1.0 may be the final post-publication notification, too late to test cancellation.
                if fraction >= options.cancelAt, fraction < 1 {
                    work.cancel()
                    return fraction
                }
            }
            return nil
        }
        do {
            _ = try await work.value
        } catch {
            updates.continuation.finish()
            let requestedAt = await monitor.value
            guard error is CancellationError, let requestedAt else { throw error }
            let outputExists = FileManager.default.fileExists(atPath: options.destination.path)
            let partialURL = options.destination.deletingPathExtension().appendingPathExtension("partial").appendingPathExtension(options.destination.pathExtension)
            let partialExists = FileManager.default.fileExists(atPath: partialURL.path)
            let lockExists = FileManager.default.fileExists(atPath: partialURL.appendingPathExtension("lock").path)
            guard !outputExists, !partialExists, !lockExists else { throw GoatlingError.invalid("Cancelled export left an output, partial or reservation file.") }
            struct Summary: Encodable {
                let cancelled: Bool; let requestedAtProgress: Double; let expectedDuration: Double
                let outputExists: Bool; let partialExists: Bool; let lockExists: Bool
            }
            try Headless.printJSON(Summary(cancelled: true, requestedAtProgress: requestedAt, expectedDuration: built.map.outputDuration,
                                          outputExists: outputExists, partialExists: partialExists, lockExists: lockExists))
            return
        }
        updates.continuation.finish()
        _ = await monitor.value
        throw GoatlingError.invalid("Export finished before cancellation could be tested. Use a longer source or lower --cancel-at. The completed output was retained.")
    }
    private static func credential(_ provider: APIProvider) async throws -> String {
        let variable = provider == .openai ? "OPENAI_API_KEY" : "ANTHROPIC_API_KEY"
        if let value = ProcessInfo.processInfo.environment[variable]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        guard let value = try await KeyStore().read(provider) else { throw GoatlingError.invalid("Missing \(provider.rawValue) key. Set it in Settings or provide \(variable).") }
        return value
    }
    private static func stderr(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
}
