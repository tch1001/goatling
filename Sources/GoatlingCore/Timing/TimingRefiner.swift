import Foundation
import CryptoKit

public struct TimingQuality: Codable, Sendable, Equatable {
    public var wordCount: Int
    public var alignedWords: Int
    public var movedOver100MS: Int
    public var collapsedBefore: Int
    public var collapsedAfter: Int
    public var collapsedRunsBefore: Int
    public var collapsedRunsAfter: Int
    public var stretchedBefore: Int
    public var stretchedAfter: Int
}
public struct TimingAlignment: Codable, Sendable, Equatable {
    public var schemaVersion = 1
    public var key: String
    public var engine: String
    public var timings: [TimeSpan]
    public var quality: TimingQuality
    public var notice: String?
}
public enum TimingRefiner {
    public static let version = 1
    public static func key(transcript: ClipTranscript, audio: AnalyzedAudio) -> String {
        let identity = "\(version)|\(audio.analysis.sourceHash ?? "unknown")|\(audio.analysis.thresholdDB)|\(transcript.source.fingerprint.quickHash)|\(transcript.params.language ?? "auto")|" + transcript.words.map { "\($0.text)@\($0.start):\($0.end)" }.joined(separator: "|")
        var data = Data(identity.utf8); data.append(contentsOf: audio.envelope)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    /// Exact normalized-token LCS; bounded blocks keep long recordings' memory bounded.
    public static func match(_ words: [Word], _ recognized: [Word]) -> [(Int, Int)] {
        let a = words.map { TextNormalizer.normalize($0.text) }, b = recognized.map { TextNormalizer.normalize($0.text) }
        func block(_ left: Range<Int>, _ right: Range<Int>) -> [(Int, Int)] {
            let width = right.count + 1
            var table = [UInt16](repeating: 0, count: (left.count + 1) * width)
            guard !left.isEmpty && !right.isEmpty else { return [] }
            for i in (0..<left.count).reversed() { for j in (0..<right.count).reversed() {
                table[i * width + j] = !a[left.lowerBound + i].isEmpty && a[left.lowerBound + i] == b[right.lowerBound + j] ? table[(i + 1) * width + j + 1] + 1 : max(table[(i + 1) * width + j], table[i * width + j + 1])
            } }
            var result: [(Int, Int)] = [], i = 0, j = 0
            while i < left.count && j < right.count {
                if !a[left.lowerBound + i].isEmpty && a[left.lowerBound + i] == b[right.lowerBound + j] { result.append((left.lowerBound + i, right.lowerBound + j)); i += 1; j += 1 }
                else if table[(i + 1) * width + j] >= table[i * width + j + 1] { i += 1 } else { j += 1 }
            }
            return result
        }
        if a.count * b.count <= 4_000_000 { return block(a.indices, b.indices) }
        var result: [(Int, Int)] = [], cursor = 0
        for start in stride(from: 0, to: words.count, by: 500) {
            let end = min(words.count, start + 500)
            let cap = min(b.count, max(cursor, Int(Double(end) / Double(max(1, words.count)) * Double(b.count)) + 150))
            let matches = block(start..<end, cursor..<cap); result += matches
            if let last = matches.last { cursor = last.1 + 1 }
        }
        return result
    }
    public static func refine(transcript: ClipTranscript, recognized: [Word], audio: AnalyzedAudio, duration: Double, notice: String? = nil) -> TimingAlignment {
        let original = transcript.words
        var words = envelopeFallback(original, audio: audio, duration: duration)
        let matches = match(original, recognized).filter { recognized[$0.1].start.isFinite && recognized[$0.1].end.isFinite && recognized[$0.1].start < duration && recognized[$0.1].end > max(0, recognized[$0.1].start) }
        var anchors: [Int: Word] = [:]
        for (i, j) in matches { anchors[i] = recognized[j] }
        if !matches.isEmpty {
            for (i, value) in anchors { words[i].start = max(0, value.start); words[i].end = min(duration, value.end) }
            let boundaries = [-1] + matches.map(\.0) + [words.count]
            for (left, right) in zip(boundaries, boundaries.dropFirst()) where right - left > 1 {
                let start = left >= 0 ? words[left].end : 0
                let end = right < words.count ? words[right].start : duration
                spread(&words, indices: Array((left + 1)..<right), start: start, end: end, audio: audio)
            }
        }
        // Keep identities/text/order unchanged; invalid or overlapping ASR timestamps
        // cannot create duplicated source ranges. Manual overrides are applied later.
        for i in words.indices {
            words[i].start = min(max(0, words[i].start), max(0, duration - 0.001))
            words[i].end = min(duration, max(words[i].start + 0.001, words[i].end))
            if i > 0 && words[i - 1].end > words[i].start {
                let boundary = max(words[i - 1].start + 0.001, min(words[i].end - 0.001, (words[i - 1].end + words[i].start) / 2))
                words[i - 1].end = boundary; words[i].start = boundary
            }
        }
        func collapsed(_ list: [Word]) -> Int { list.filter { $0.end - $0.start < 0.04 }.count }
        func collapsedRuns(_ list: [Word]) -> Int {
            var count = 0, inRun = false
            for i in list.indices {
                let collapsed = list[i].end - list[i].start < 0.04
                if collapsed && (!inRun || (i > 0 && list[i].start - list[i - 1].end >= 0.12)) { count += 1 }
                inRun = collapsed
            }
            return count
        }
        func stretched(_ list: [Word]) -> Int { list.filter { $0.end - $0.start > 1 }.count }
        let quality = TimingQuality(wordCount: words.count, alignedWords: anchors.count,
            movedOver100MS: zip(original, words).filter { max(abs($0.start - $1.start), abs($0.end - $1.end)) > 0.1 }.count,
            collapsedBefore: collapsed(original), collapsedAfter: collapsed(words), collapsedRunsBefore: collapsedRuns(original), collapsedRunsAfter: collapsedRuns(words), stretchedBefore: stretched(original), stretchedAfter: stretched(words))
        return .init(key: key(transcript: transcript, audio: audio), engine: matches.isEmpty ? "energy-fallback" : "apple-speech", timings: words.map { .init($0.start, $0.end) }, quality: quality, notice: notice)
    }
    public static func envelopeFallback(_ source: [Word], audio: AnalyzedAudio, duration: Double) -> [Word] {
        var words = source
        // Trim only leading/trailing low-energy material; never split a word's voiced interior.
        for i in words.indices where words[i].end - words[i].start > 0.25 {
            let voiced = voicedFrames(from: words[i].start, to: words[i].end, audio: audio)
            if let first = voiced.first, let last = voiced.last {
                words[i].start = max(words[i].start, Double(first) * audio.analysis.hop - 0.02)
                words[i].end = min(words[i].end, Double(last + 1) * audio.analysis.hop + 0.02)
            }
        }
        var i = 0
        while i < words.count {
            guard words[i].end - words[i].start < 0.04 else { i += 1; continue }
            var end = i + 1
            while end < words.count && words[end].end - words[end].start < 0.04 && words[end].start - words[end - 1].end < 0.12 { end += 1 }
            let lo = i > 0 ? words[i - 1].end : 0, hi = end < words.count ? words[end].start : duration
            if hi - lo >= Double(end - i) * 0.04 { spread(&words, indices: Array(i..<end), start: lo, end: hi, audio: audio) }
            i = end
        }
        return words
    }
    private static func voicedFrames(from start: Double, to end: Double, audio: AnalyzedAudio) -> [Int] {
        guard start.isFinite, end.isFinite, end > start, !audio.envelope.isEmpty else { return [] }
        let lo = max(0, min(audio.envelope.count, Int(ceil(start / audio.analysis.hop))))
        let hi = max(lo, min(audio.envelope.count, Int(floor(end / audio.analysis.hop))))
        return (lo..<hi).filter { Double(audio.envelope[$0]) - 100 >= audio.analysis.thresholdDB }
    }
    private static func spread(_ words: inout [Word], indices: [Int], start: Double, end: Double, audio: AnalyzedAudio) {
        guard !indices.isEmpty, end > start else { return }
        let voiced = voicedFrames(from: start, to: end, audio: audio)
        for (offset, index) in indices.enumerated() {
            if voiced.count >= indices.count * 2 {
                let a = voiced[offset * voiced.count / indices.count], b = voiced[min(voiced.count - 1, (offset + 1) * voiced.count / indices.count - 1)]
                words[index].start = max(start, Double(a) * audio.analysis.hop)
                words[index].end = min(end, Double(b + 1) * audio.analysis.hop)
            } else {
                words[index].start = start + (end - start) * Double(offset) / Double(indices.count)
                words[index].end = start + (end - start) * Double(offset + 1) / Double(indices.count)
            }
        }
    }
    public static func effective(_ transcript: ClipTranscript, alignment: TimingAlignment?, audio: AnalyzedAudio?, edit: EditState, duration: Double) -> ClipTranscript {
        var value = transcript
        if let alignment, alignment.timings.count == value.words.count {
            for i in value.words.indices { value.words[i].start = alignment.timings[i].start; value.words[i].end = alignment.timings[i].end }
        } else if let audio {
            let fallback = refine(transcript: transcript, recognized: [], audio: audio, duration: duration)
            for i in value.words.indices { value.words[i].start = fallback.timings[i].start; value.words[i].end = fallback.timings[i].end }
        }
        for (i, range) in edit.wordTimings[value.clipID] ?? [:] where value.words.indices.contains(i) && range.start.isFinite && range.end.isFinite && range.end > range.start {
            value.words[i].start = max(0, min(duration, range.start)); value.words[i].end = min(duration, range.end)
        }
        return value
    }
}
