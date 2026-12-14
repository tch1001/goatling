import Foundation
public enum SilenceDetector {
    public static func marks(runs: [SilentRun], duration: Double, settings: CleanupSettings) -> [TokenID: Mark] {
        guard settings.cutSilences else { return [:] }
        var marks: [TokenID: Mark] = [:]
        for (i, run) in runs.enumerated() {
            let edge = run.start <= 0.01 || duration - run.end <= 0.01
            if run.duration + 1e-9 >= (edge ? min(0.3, settings.minSilence) : settings.minSilence) {
                marks[.gap(i)] = .init(source: .silence, cut: true, reason: String(format: "silence %.1f s", run.duration))
            }
        }
        return marks
    }
}
/// Regenerate detector opinions while preserving manual choices and Claude marks.
public enum DetectionRunner {
    public static func mergeLocal(_ generated: EditState, into existing: EditState, clips: [UUID]) -> EditState {
        var result = existing
        for clip in clips {
            for token in (result.tokens[clip] ?? [:]).keys { result.tokens[clip]?[token]?.marks.removeAll { [.silence, .filler, .retake].contains($0.source) } }
            for (token, state) in generated.tokens[clip] ?? [:] {
                let marks = state.marks.filter { [.silence, .filler, .retake].contains($0.source) }
                if !marks.isEmpty { result.tokens[clip, default: [:]][token, default: .init()].marks += marks }
            }
            result.tokens[clip] = result.tokens[clip]?.filter { !$0.value.marks.isEmpty || $0.value.manual != nil }
        }
        return result
    }
    public static func project(_ project: ProjectManifest, audio: [UUID: AnalyzedAudio], transcripts: [UUID: ClipTranscript]) async -> EditState {
        let work: @Sendable () -> EditState = {
            var edit = project.edit
            for clip in project.clips {
                if let analyzed = audio[clip.id] { edit = run(clip: clip, analysis: analyzed.analysis, transcript: transcripts[clip.id], settings: project.settings.cleanup, existing: edit) }
            }
            return edit
        }
        if transcripts.values.reduce(0, { $0 + $1.words.count }) > 2000 { return await Task.detached(operation: work).value }
        return work()
    }
    public static func run(clip: Clip, analysis: ClipAudioAnalysis, transcript: ClipTranscript? = nil, settings: CleanupSettings, existing: EditState) -> EditState {
        var result = existing
        var states = result.tokens[clip.id] ?? [:]
        for key in states.keys {
            states[key]?.marks.removeAll { $0.source == .silence || $0.source == .filler || $0.source == .retake }
        }
        for (key, mark) in SilenceDetector.marks(runs: analysis.runs, duration: clip.duration, settings: settings) {
            states[key, default: .init()].marks.append(mark)
        }
        if let transcript {
            for (token, mark) in FillerDetector.marks(words: transcript.words, runs: analysis.runs, settings: settings) { states[token, default: .init()].marks.append(mark) }
            for (token, mark) in RetakeDetector.detect(words: transcript.words, runs: analysis.runs, settings: settings).marks { states[token, default: .init()].marks.append(mark) }
        }
        states = states.filter { !$0.value.marks.isEmpty || $0.value.manual != nil }
        result.tokens[clip.id] = states
        return RetakeReconciler.reconcile(result, clip: clip.id, words: transcript?.words ?? [], runs: analysis.runs, settings: settings)
    }
}
