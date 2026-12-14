import Foundation

public enum CutPlanner {
    public static func keepRanges(clip: Clip, words: [Word] = [], audio: AnalyzedAudio? = nil,
                                  edit: EditState, settings: CleanupSettings) -> [TimeSpan] {
        guard clip.duration > 0 else { return [] }
        let timedWords = words.enumerated().map { i, word in
            if let range = edit.wordTimings[clip.id]?[i] { return Word(text: word.text, start: range.start, end: range.end) }
            return word
        }
        let states = edit.tokens[clip.id] ?? [:]
        let manualRanges = RangeCuts.union((edit.rangeCuts[clip.id] ?? []).map { .init(max(0, $0.start), min(clip.duration, $0.end)) })
        let manualUntranscribed = states.contains { token, state in
            if case .hole = token.base { return state.manual != nil }
            return false
        }
        guard clip.audio != nil || !(edit.splits[clip.id] ?? []).isEmpty || manualUntranscribed, !states.isEmpty || !manualRanges.isEmpty else { return [.init(0, clip.duration)] }
        let sourceRuns = Partition.effectiveRuns(audio?.analysis.runs ?? [], clip: clip.id, edit: edit)
        let partition = Partition.resolve(words: timedWords, runs: sourceRuns, duration: clip.duration, audio: audio, gapFragments: edit.gapFragments[clip.id] ?? [:])
        let divided = UserSplits.subdivide(partition, clip: clip.id, edit: edit)
        let parts = divided.pieces.filter { $0.token.partID != nil }
        let splitBases = Set(parts.map { $0.token.base })
        let words = partition.words
        let holes = partition.pieces.filter { if case .hole = $0.token { return true }; return false }
        let pauses = partition.pieces.filter { if case .gap = $0.token { return true }; return false }
        let runs = pauses.map { SilentRun(start: $0.span.start, end: $0.span.end) }
        let keptWords = divided.pieces.compactMap { piece -> Word? in
            guard case .word = piece.token.base, !edit.state(clip: clip.id, token: piece.token).decision.isCut else { return nil }
            return .init(text: "", start: piece.span.start, end: piece.span.end)
        }
        var raw: [TimeSpan] = [], shortenedPauses: [TimeSpan] = []
        for (token, state) in states where state.decision.isCut {
            switch token {
            case .word(let i) where words.indices.contains(i) && !splitBases.contains(token): raw.append(.init(words[i].start, words[i].end))
            case .hole: raw += divided.pieces.filter { $0.token == token }.map(\.span)
            case .gap:
                let pieces = divided.pieces.filter { $0.token == token }
                let total = pieces.reduce(0) { $0 + $1.span.duration }
                for piece in pieces {
                    let run = piece.span
                    if let target = settings.pauseTarget {
                        let retained = min(total, max(0, target)) * run.duration / max(0.001, total)
                        let ratio = settings.padAfterSpeech / max(0.001, settings.padAfterSpeech + settings.padBeforeSpeech)
                        let a = run.start + retained * ratio, b = run.end - retained * (1 - ratio)
                        if b - a >= 0.06 { shortenedPauses.append(.init(a, b)) }
                    } else { raw.append(run) }
                }
            default: break
            }
        }
        // Bridge a short automatic pause between two cut words, but respect an explicit keep.
        for piece in divided.pieces where { if case .gap = piece.token { return true }; return false }() && piece.span.duration < settings.minSilence && states[piece.token]?.manual != .keep {
            let run = piece.span
            let left = Array(words.enumerated()).last { $0.element.end <= run.start + 0.05 }
            let right = words.enumerated().first { $0.element.start >= run.end - 0.05 }
            if let left, let right, states[.word(left.offset)]?.decision.isCut == true,
               states[.word(right.offset)]?.decision.isCut == true {
                raw.append(.init(run.start, run.end))
            }
        }
        func protectsWord(_ a: Double, _ b: Double) -> Bool {
            keptWords.contains { let mid = ($0.start + $0.end) / 2; return mid >= a && mid <= b }
        }
        func merge(_ ranges: [TimeSpan], distance: Double) -> [TimeSpan] {
            var result: [TimeSpan] = []
            for r in ranges.sorted(by: { $0.start < $1.start }) where r.end > r.start {
                if let last = result.last, r.start <= last.end + distance,
                   r.start <= last.end || !protectsWord(last.end, r.start) {
                    result[result.count - 1].end = max(last.end, r.end)
                } else { result.append(r) }
            }
            return result
        }
        raw = merge(raw, distance: 0.05)
        var cuts: [TimeSpan] = []
        for var cut in raw {
            let originalStart = cut.start, originalEnd = cut.end
            let leftKept = keptWords.last { $0.start < originalStart }
            let rightKept = keptWords.first { $0.end > originalEnd }
            // A run touching the edge extends it outward. Pads then retain breathing room.
            let leftRun = runs.first { $0.start <= cut.start + 0.05 && $0.end >= cut.start - 0.05 }
            let rightRun = runs.last { $0.start <= cut.end + 0.05 && $0.end >= cut.end - 0.05 }
            if let leftRun { cut.start = min(cut.start, leftRun.start) }
            if let rightRun { cut.end = max(cut.end, rightRun.end) }
            if cut.start <= 0.1 { cut.start = 0 }
            else if let leftRun { cut.start = max(cut.start, leftRun.start + settings.padAfterSpeech) }
            else { cut.start = snapped(cut.start, lower: leftKept?.end ?? 0,
                                       upper: originalStart, audio: audio) }
            if cut.end >= clip.duration - 0.1 { cut.end = clip.duration }
            else if let rightRun { cut.end = min(cut.end, rightRun.end - settings.padBeforeSpeech) }
            else { cut.end = snapped(cut.end, lower: originalEnd,
                                     upper: rightKept?.start ?? clip.duration, audio: audio) }
            if let leftKept { cut.start = max(cut.start, leftKept.end) }
            if let rightKept { cut.end = min(cut.end, rightKept.start) }
            cut.start = max(0, cut.start); cut.end = min(clip.duration, cut.end)
            if cut.duration >= 0.06 - 1e-9 { cuts.append(cut) }
        }
        cuts = merge(cuts + shortenedPauses, distance: 0)
        if cuts.count > 1 {
            var i = 0
            while i + 1 < cuts.count {
                let a = cuts[i].end, b = cuts[i + 1].start
                if b - a < 0.20 - 1e-9 {
                    let wordsInIsland = keptWords.filter { let mid = ($0.start + $0.end) / 2; return mid >= a && mid <= b }
                    if wordsInIsland.isEmpty {
                        cuts[i].end = cuts[i + 1].end; cuts.remove(at: i + 1); continue
                    } else {
                        cuts[i].end = min(cuts[i].end, wordsInIsland.map(\.start).min()!)
                        cuts[i + 1].start = max(cuts[i + 1].start, wordsInIsland.map(\.end).max()!)
                    }
                }
                i += 1
            }
        }
        let step: Double
        if clip.video?.isVariableFrameRate == true { step = 1 / 600 }
        else if let value = clip.video?.minFrameDurationValue, let scale = clip.video?.minFrameDurationTimescale, value > 0, scale > 0 {
            step = Double(value) / Double(scale)
        } else { step = 1 / max(1, clip.video?.nominalFPS ?? 30) }
        func quantize(_ t: Double) -> Double {
            if t <= 0 { return 0 }; if t >= clip.duration { return clip.duration }
            return min(clip.duration, max(0, (t / step).rounded() * step))
        }
        cuts = merge(cuts.map { .init(quantize($0.start), quantize($0.end)) }, distance: 0)
        // No snap, silence extension or frame rounding may enter a kept refined word.
        // Subtract kept words AFTER those operations, rounding keeps outward.
        // Untranscribed pieces the user explicitly kept are protected like kept words.
        // Ambiguous overlapping ASR speech retains the older conservative safety rule:
        // a kept word's overlap with another word stays audible. Detected silence is
        // excluded here, otherwise this would reintroduce absorbed-pause protection.
        let overlapProtection = timedWords.enumerated().filter { states[.word($0.offset)]?.decision.isCut != true && !splitBases.contains(.word($0.offset)) }.flatMap { i, word in
            timedWords.enumerated().filter { $0.offset != i }.compactMap { _, other -> TimeSpan? in
                let a = max(word.start, other.start), b = min(word.end, other.end)
                return b > a ? TimeSpan(a, b) : nil
            }
        }
        let safeOverlaps = RangeCuts.subtract(sourceRuns.map { .init($0.start, $0.end) }, from: overlapProtection)
        let protected = words.enumerated().filter { states[.word($0.offset)]?.decision.isCut != true }.map { TimeSpan($0.element.start, $0.element.end) }
            + holes.filter { states[$0.token]?.manual == .keep }.map { $0.span } + safeOverlaps
        for span in protected {
            let a = max(0, floor(span.start / step) * step), b = min(clip.duration, ceil(span.end / step) * step)
            cuts = cuts.flatMap { cut -> [TimeSpan] in
                guard cut.start < b && cut.end > a else { return [cut] }
                var parts: [TimeSpan] = []
                if cut.start < a { parts.append(.init(cut.start, a)) }
                if cut.end > b { parts.append(.init(b, cut.end)) }
                return parts.filter { $0.duration >= 0.06 - 1e-9 }
            }
        }
        // Explicit blade parts replace the baseline decision inside their base piece.
        // Round their shared wall once, so adjacent cut/kept parts meet exactly.
        let partCoverage = parts.map { TimeSpan(quantize($0.span.start), quantize($0.span.end)) }
        cuts = RangeCuts.subtract(partCoverage, from: cuts)
        cuts += parts.filter { edit.state(clip: clip.id, token: $0.token).decision.isCut }.map { .init(quantize($0.span.start), quantize($0.span.end)) }
        // Keep unsplit speech protected, even if raw ASR spans overlapped this word.
        let unsplitKeeps = partition.pieces.filter { piece in
            if case .word = piece.token { return !splitBases.contains(piece.token) && !edit.state(clip: clip.id, token: piece.token).decision.isCut }
            return false
        }.map(\.span) + safeOverlaps
        cuts = RangeCuts.subtract(unsplitKeeps.map { .init(max(0, floor($0.start / step) * step), min(clip.duration, ceil($0.end / step) * step)) }, from: cuts)
        // Hand-drawn range cuts are explicit: applied exactly (frame-rounded) after word protection.
        cuts = merge(cuts + manualRanges.map { .init(quantize($0.start), quantize($0.end)) }.filter { $0.end > $0.start }, distance: 0)
        var keeps: [TimeSpan] = [], cursor = 0.0
        for cut in cuts {
            if cut.start > cursor { keeps.append(.init(cursor, cut.start)) }
            cursor = max(cursor, cut.end)
        }
        if cursor < clip.duration { keeps.append(.init(cursor, clip.duration)) }
        return keeps
    }
    private static func snapped(_ time: Double, lower: Double, upper: Double, audio: AnalyzedAudio?) -> Double {
        guard lower <= upper else { return min(max(time, upper), lower) }
        guard let audio, !audio.envelope.isEmpty else { return min(upper, max(lower, time)) }
        let hop = audio.analysis.hop
        let low = max(0, Int(ceil(max(lower, time - 0.15) / hop)))
        let high = min(audio.envelope.count - 1, Int(floor(min(upper, time + 0.15) / hop)))
        guard low <= high else { return min(upper, max(lower, time)) }
        let index = (low...high).min {
            let a = audio.envelope[$0], b = audio.envelope[$1]
            return a == b ? abs(Double($0) * hop - time) < abs(Double($1) * hop - time) : a < b
        }!
        return Double(index) * hop
    }
    public static func plan(_ project: ProjectManifest, audio: [UUID: AnalyzedAudio], transcripts: [UUID: ClipTranscript] = [:]) -> [[TimeSpan]] {
        var resolved = transcripts
        for clip in project.clips {
            guard var transcript = transcripts[clip.id] else { continue }
            var cache = PartitionCache()
            transcript.words = cache.resolve(clip: clip.id, words: transcript.words, runs: audio[clip.id]?.analysis.runs ?? [], duration: clip.duration, audio: audio[clip.id], edit: project.edit).words
            resolved[clip.id] = transcript
        }
        let edit = RetakeReconciler.project(project, audio: audio, transcripts: resolved)
        return project.clips.map { keepRanges(clip: $0, words: transcripts[$0.id]?.words ?? [], audio: audio[$0.id], edit: edit, settings: project.settings.cleanup) }
    }
}
