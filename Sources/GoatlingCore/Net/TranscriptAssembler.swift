import Foundation

public struct ChunkResponse: Codable, Sendable, Equatable {
    public var start: Double
    public var response: WhisperResponse
    public init(start: Double, response: WhisperResponse) { self.start = start; self.response = response }
}
public struct AssemblyResult: Sendable {
    public var transcript: ClipTranscript
    public var hallucinationsDropped: Int
    public var segmentsOnly: Bool
    public var punctuationFallbacks: Int
}
public enum TranscriptAssembler {
    public static func assemble(clip: Clip, chunks: [ChunkResponse], runs: [SilentRun], params: TranscriptionParams) -> AssemblyResult {
        var words: [Word] = [], parts: [WhisperResponse.Part] = []
        var dropped = 0, duplicates = 0, input = 0, repaired = 0, fallback = false, mismatches = 0
        for chunk in chunks.sorted(by: { $0.start < $1.start }) {
            let source = chunk.response
            var entries = source.words ?? []
            if entries.isEmpty, let segments = source.segments, !segments.isEmpty {
                fallback = true
                for segment in segments where segment.end > segment.start {
                    let texts = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
                    for (i, text) in texts.enumerated() {
                        let step = (segment.end - segment.start) / Double(texts.count)
                        entries.append(.init(word: text, start: segment.start + Double(i) * step, end: segment.start + Double(i + 1) * step))
                    }
                }
            }
            input += entries.count
            var local: [Word] = []
            for e in entries {
                let text = e.word.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawStart = e.start.isFinite ? e.start + chunk.start : (local.last?.end ?? chunk.start)
                let start = max(0, min(max(0, clip.duration - 0.001), rawStart))
                let rawEnd = e.end.isFinite ? e.end + chunk.start : start + 0.02
                let end = min(clip.duration, max(start + 0.001, rawEnd))
                // Only a silent TAIL, with no segment support (or explicit no-speech
                // confidence), is removable. Quiet interior words are real speech too.
                let support = (source.segments ?? []).first { e.start >= $0.start && e.start < $0.end }
                let tail = runs.contains { $0.duration >= 1 && $0.end >= clip.duration - 0.05 && start >= $0.start && end <= $0.end }
                if tail && (support == nil || (support?.no_speech_prob ?? 0) >= 0.8) { dropped += 1; continue }
                // Deduplicate only the overlap of DIFFERENT chunks. Repeated words in
                // one response, including identical timestamps, are never duplicates.
                if words.contains(where: { max($0.start, start) < min($0.end, end) && abs($0.start - start) < 0.02 && abs($0.end - end) < 0.02 && TextNormalizer.normalize($0.text) == TextNormalizer.normalize(text) }) {
                    duplicates += 1; continue
                }
                if rawStart != start || rawEnd != end { repaired += 1 }
                local.append(Word(text: text, start: start, end: end))
            }
            for var part in source.segments ?? [] {
                part.start += chunk.start; part.end += chunk.start
                let indices = local.indices.filter { (local[$0].start + local[$0].end) / 2 >= part.start && (local[$0].start + local[$0].end) / 2 < part.end }
                let text = part.text.split(whereSeparator: \.isWhitespace).map(String.init)
                for (offset, index) in indices.enumerated() {
                    guard offset < text.count, TextNormalizer.normalize(local[index].text) == TextNormalizer.normalize(text[offset]) else { mismatches += 1; break }
                    local[index].text = text[offset]
                }
                parts.append(part)
            }
            words.append(contentsOf: local)
        }
        // Stable ordering matters when Whisper gives several real words one timestamp.
        words = words.enumerated().sorted { $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start }.map(\.element)
        var i = 0
        while i < words.count {
            var j = i + 1
            while j < words.count && words[j].start <= words[i].start + 0.000001 { j += 1 }
            if j - i > 1 {
                let start = words[i].start
                let end = min(clip.duration, j < words.count ? words[j].start : max(start + 0.02 * Double(j - i), words[(j - 1)].end))
                let step = (end - start) / Double(j - i)
                for k in i..<j { words[k].start = start + Double(k - i) * step; words[k].end = start + Double(k - i + 1) * step; repaired += 1 }
            }
            i = j
        }
        if words.count > 1 {
            for i in 0..<(words.count - 1) { words[i].end = min(words[i].end, words[i + 1].start) }
        }
        let segments: [Segment] = parts.compactMap { part in
            let indices = words.indices.filter { words[$0].start >= part.start && words[$0].start < part.end }
            guard let first = indices.first else { return nil }
            return Segment(start: max(0, part.start), end: min(clip.duration, part.end), firstWord: first, wordCount: indices.count, avgLogProb: part.avg_logprob, noSpeechProb: part.no_speech_prob)
        }
        var params = params; params.detectedLanguage = chunks.sorted { $0.start < $1.start }.compactMap { $0.response.language }.first
        var transcript = ClipTranscript(clipID: clip.id, source: clip.media, params: params, words: words, segments: segments)
        transcript.assembly = .init(inputWords: input, overlapDuplicatesRemoved: duplicates, hallucinatedTailRemoved: dropped, timestampsRepaired: repaired)
        return .init(transcript: transcript, hallucinationsDropped: dropped, segmentsOnly: fallback, punctuationFallbacks: mismatches)
    }
}
