import Foundation
public struct SubtitleCue: Sendable, Equatable {
    public var start: Double; public var end: Double; public var text: String
}
public enum SRTWriter {
    public static func cues(project: ProjectManifest, transcripts: [UUID: ClipTranscript], map: TimelineMap, audio: [UUID: AnalyzedAudio] = [:]) -> [SubtitleCue] {
        struct TimedWord { var clip: Int; var text: String; var start: Double; var end: Double }
        var words: [TimedWord] = []
        for (index, clip) in project.clips.enumerated() {
            let segments = map.segments.filter { $0.clipIndex == index }
            let timed = (transcripts[clip.id]?.words ?? []).enumerated().map { i, word in
                project.edit.wordTimings[clip.id]?[i].map { Word(text: word.text, start: $0.start, end: $0.end) } ?? word
            }
            let partition = Partition.resolve(words: timed, runs: Partition.effectiveRuns(audio[clip.id]?.analysis.runs ?? [], clip: clip.id, edit: project.edit), duration: clip.duration, audio: audio[clip.id], gapFragments: project.edit.gapFragments[clip.id] ?? [:])
            let divided = UserSplits.subdivide(partition, clip: clip.id, edit: project.edit)
            let effective = divided.words
            for (i, word) in effective.enumerated() {
                var word = word
                word.text = project.edit.text(clip: clip.id, word: i, original: word.text)
                let audible = divided.pieces.filter { $0.token.base == .word(i) && !project.edit.state(clip: clip.id, token: $0.token).decision.isCut }
                let intersections = audible.flatMap { piece in
                    segments.compactMap { segment -> TimeSpan? in
                        let a = max(piece.span.start, segment.srcStart), b = min(piece.span.end, segment.srcEnd)
                        return b > a ? .init(segment.outStart + a - segment.srcStart, segment.outStart + b - segment.srcStart) : nil
                    }
                }
                guard let start = intersections.map(\.start).min(), let end = intersections.map(\.end).max() else { continue }
                if end > start { words.append(.init(clip: index, text: word.text, start: start, end: end)) }
            }
        }
        var result: [SubtitleCue] = [], current: [TimedWord] = []
        func flush() {
            if let first = current.first, let last = current.last { result.append(.init(start: first.start, end: min(first.start + 6, last.end), text: current.map(\.text).joined(separator: " "))) }
            current = []
        }
        for word in words {
            if let first = current.first, let last = current.last {
                if word.clip != last.clip || word.start - last.end >= 0.6 || current.count >= 12 || current.map(\.text).joined(separator: " ").count + 1 + word.text.count > 84 || word.end - first.start > 6 { flush() }
            }
            current.append(word)
            if TextNormalizer.sentenceEnd(word.text) { flush() }
        }
        flush()
        for i in result.indices {
            let next = i + 1 < result.count ? result[i + 1].start : map.outputDuration
            result[i].end = min(next, map.outputDuration, max(result[i].end, result[i].start + 0.7))
        }
        return result.filter { $0.end > $0.start }
    }
    public static func render(_ cues: [SubtitleCue]) -> String {
        cues.enumerated().map { i, cue in "\(i + 1)\n\(timestamp(cue.start)) --> \(timestamp(cue.end))\n\(cue.text)\n" }.joined(separator: "\n")
    }
    public static func write(_ text: String, to url: URL) throws { try AtomicFile.write(Data(text.utf8), to: url) }
    private static func timestamp(_ value: Double) -> String {
        let ms = max(0, Int((value * 1000).rounded()))
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
