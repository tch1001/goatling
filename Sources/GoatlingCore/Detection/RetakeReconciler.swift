import Foundation

/// Automatic sources may not collectively erase every take. Manual decisions remain sacred.
public enum RetakeReconciler {
    public static func reconcile(_ edit: EditState, clip: UUID, words: [Word], runs: [SilentRun], settings: CleanupSettings) -> EditState {
        var enabled = settings; enabled.cutRetakes = true
        let groups = RetakeDetector.detect(words: words, runs: runs, settings: enabled).groups
        var result = edit
        for token in (result.tokens[clip] ?? [:]).keys { result.tokens[clip]?[token]?.protectedByRetake = nil }
        for group in groups {
            // Prefer the last complete take; unfinished ellipsis takes rank below complete ones.
            let ranked = group.takes.sorted { a, b in
                let ac = a.last.map { !words[$0].text.hasSuffix("...") && !words[$0].text.hasSuffix("…") } ?? false
                let bc = b.last.map { !words[$0].text.hasSuffix("...") && !words[$0].text.hasSuffix("…") } ?? false
                if ac != bc { return ac }
                return (a.last ?? 0) > (b.last ?? 0)
            }
            guard let survivor = ranked.first(where: { take in !take.contains { result.tokens[clip]?[.word($0)]?.manual == .cut } }) else { continue }
            for word in survivor { result.tokens[clip, default: [:]][.word(word), default: .init()].protectedByRetake = true }
            // Demote the ENTIRE offending LLM range, including a range that straddles a group.
            let llmGroups = Set(survivor.flatMap { result.tokens[clip]?[.word($0)]?.marks ?? [] }.filter { $0.cut && $0.source == .llm }.compactMap(\.group))
            for token in (result.tokens[clip] ?? [:]).keys {
                let protects: Bool
                switch token {
                case .word(let i): protects = survivor.contains(i)
                case .gap(let i): protects = runs.indices.contains(i) && survivor.contains { words[$0].start < runs[i].end && words[$0].end > runs[i].start }
                case .hole, .part: protects = false
                }
                guard var state = result.tokens[clip]?[token] else { continue }
                for i in state.marks.indices where state.marks[i].cut {
                    if protects || (state.marks[i].source == .llm && state.marks[i].group.map(llmGroups.contains) == true) {
                        state.marks[i].cut = false
                        state.marks[i].reason += " · review: protects final complete retake"
                    }
                }
                result.tokens[clip]?[token] = state
            }
        }
        return result
    }
    public static func project(_ project: ProjectManifest, audio: [UUID: AnalyzedAudio], transcripts: [UUID: ClipTranscript]) -> EditState {
        var edit = project.edit
        for clip in edit.tokens.keys { for token in edit.tokens[clip]!.keys {
            for i in edit.tokens[clip]![token]!.marks.indices {
                if edit.tokens[clip]![token]!.marks[i].source == .llm { edit.tokens[clip]![token]!.marks[i].suppressed = !project.settings.cleanup.cutAI }
            }
        } }
        for clip in project.clips { if let t = transcripts[clip.id] {
            edit = reconcile(edit, clip: clip.id, words: t.words, runs: audio[clip.id]?.analysis.runs ?? [], settings: project.settings.cleanup)
        } }
        return edit
    }
}
