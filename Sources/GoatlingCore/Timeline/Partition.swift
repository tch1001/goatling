import Foundation

/// Hole identity follows its left neighbour, even when an edge moves.
public enum HoleAnchor: Hashable, Sendable { case start, word(Int), gap(Int) }
public struct AudioPiece: Sendable, Equatable {
    public var token: TokenID
    public var span: TimeSpan
    public init(_ token: TokenID, _ span: TimeSpan) { self.token = token; self.span = span }
}
public struct ClipPartition: Sendable, Equatable {
    /// One speech interval per immutable word index. Text is deliberately original.
    public var words: [Word]
    /// Sorted, positive, contiguous, non-overlapping coverage of the whole source clip.
    /// A pause split by a protected short word retains its original gap ID on both pieces.
    public var pieces: [AudioPiece]
    public var tokenSpans: [TokenID: TimeSpan]
    public init(words: [Word], pieces: [AudioPiece]) {
        self.words = words; self.pieces = pieces; tokenSpans = [:]
        for piece in pieces {
            if let previous = tokenSpans[piece.token] { tokenSpans[piece.token] = .init(min(previous.start, piece.span.start), max(previous.end, piece.span.end)) }
            else { tokenSpans[piece.token] = piece.span }
        }
    }
    public func piece(at time: Double) -> AudioPiece? {
        let index = Partition.lowerBound(pieces.count) { pieces[$0].span.end > time }
        return pieces.indices.contains(index) && pieces[index].span.start <= time ? pieces[index] : nil
    }
}
public enum Partition {
    public static let minimumWord = 0.06
    public static let minimumHole = 0.000001
    public static func lowerBound(_ count: Int, predicate: (Int) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi { let mid = (lo + hi) / 2; if predicate(mid) { hi = mid } else { lo = mid + 1 } }
        return lo
    }
    public static func effectiveRuns(_ runs: [SilentRun], clip: UUID, edit: EditState) -> [SilentRun] {
        runs.enumerated().map { i, run in edit.gapTimings[clip]?[i].map { SilentRun(start: $0.start, end: $0.end) } ?? run }
    }
    public static func resolve(words original: [Word], runs: [SilentRun], duration: Double, audio: AnalyzedAudio? = nil, gapFragments: [Int: [TimeSpan]] = [:]) -> ClipPartition {
        guard duration.isFinite, duration > 0 else { return .init(words: original, pieces: []) }
        var words = original
        // Reserve at least 60 ms per word when the clip has room. Repair invalid/overlapping
        // input without deleting/reordering identities. Adjacent valid spans stay untouched.
        let minimum = min(minimumWord, duration / Double(max(1, words.count)))
        var cursor = 0.0
        for i in words.indices {
            let latest = duration - Double(words.count - i) * minimum
            let a = min(latest, max(cursor, words[i].start.isFinite ? words[i].start : cursor))
            let next = i + 1 < words.count ? words[i + 1].start : duration
            let b = min(duration - Double(words.count - i - 1) * minimum,
                        max(a + minimum, min(words[i].end.isFinite ? words[i].end : a + minimum, max(a + minimum, next))))
            words[i].start = a; words[i].end = b; cursor = b
        }
        let indexedRuns: [(Int, SilentRun)] = runs.enumerated().flatMap { i, run in
            (gapFragments[i] ?? [.init(run.start, run.end)]).map { (i, SilentRun(start: $0.start, end: $0.end)) }
        }
        let silence = RangeCuts.union(indexedRuns.compactMap { _, r -> TimeSpan? in
            guard r.start.isFinite, r.end.isFinite else { return nil }
            return .init(max(0, r.start), min(duration, r.end))
        })
        func energy(_ span: TimeSpan) -> Double {
            guard let audio, audio.analysis.hop > 0 else { return span.duration }
            let a = max(0, min(audio.envelope.count, Int(ceil(span.start / audio.analysis.hop))))
            let b = max(a, min(audio.envelope.count, Int(ceil(span.end / audio.analysis.hop))))
            return audio.envelope[a..<b].reduce(0) { $0 + pow(10, (Double($1) - 100) / 20) }
        }
        for i in words.indices {
            let span = TimeSpan(words[i].start, words[i].end)
            let first = lowerBound(silence.count) { silence[$0].end > span.start }
            var overlaps: [TimeSpan] = [], j = first
            while j < silence.count, silence[j].start < span.end { overlaps.append(silence[j]); j += 1 }
            guard !overlaps.isEmpty else { continue }
            let speech = RangeCuts.subtract(overlaps, from: [span], minimum: minimum)
            let chosen: TimeSpan
            if let best = speech.max(by: { energy($0) < energy($1) }) { chosen = best }
            else {
                // Whisper can put a whole word in silence. Reserve its strongest 60 ms;
                // uncertainty must never delete the word or turn it into a zero-width grip.
                var best = TimeSpan(span.start, min(span.end, span.start + minimum)), score = energy(best)
                let hop = max(0.01, audio?.analysis.hop ?? 0.01)
                for a in stride(from: span.start, through: max(span.start, span.end - minimum), by: hop) {
                    let candidate = TimeSpan(a, min(span.end, a + minimum)), value = energy(candidate)
                    if value > score { best = candidate; score = value }
                }
                chosen = best
            }
            words[i].start = chosen.start; words[i].end = chosen.end
        }
        var solids = words.enumerated().map { AudioPiece(.word($0.offset), .init($0.element.start, $0.element.end)) }
        // Subtract reserved speech from pauses. Overlapping detected/manual pauses use the
        // earlier run deterministically, preserving the original indices for all decisions.
        let orderedRuns = indexedRuns.filter { $0.1.start.isFinite && $0.1.end.isFinite }.sorted {
            $0.1.start == $1.1.start ? $0.0 < $1.0 : $0.1.start < $1.1.start
        }
        var pauseCursor = 0.0
        for (i, run) in orderedRuns {
            let a = max(0, run.start, pauseCursor), b = min(duration, run.end)
            guard b > a else { continue }
            var at = a, j = lowerBound(words.count) { words[$0].end > a }
            while j < words.count, words[j].start < b {
                if words[j].start > at { solids.append(.init(.gap(i), .init(at, min(b, words[j].start)))) }
                at = max(at, words[j].end); j += 1
            }
            if at < b { solids.append(.init(.gap(i), .init(at, b))) }
            pauseCursor = max(pauseCursor, b)
        }
        solids.sort { $0.span.start < $1.span.start }
        var pieces: [AudioPiece] = [], anchor = HoleAnchor.start
        cursor = 0
        for piece in solids where piece.span.end > piece.span.start {
            if piece.span.start > cursor { pieces.append(.init(.hole(anchor), .init(cursor, piece.span.start))) }
            pieces.append(piece); cursor = piece.span.end
            switch piece.token { case .word(let i): anchor = .word(i); case .gap(let i): anchor = .gap(i); case .hole, .part: break }
        }
        if duration > cursor { pieces.append(.init(.hole(anchor), .init(cursor, duration))) }
        return .init(words: words, pieces: pieces)
    }
    public static func segments(words: [Word], runs: [SilentRun], duration: Double) -> [AudioPiece] {
        resolve(words: words, runs: runs, duration: duration).pieces
    }
    public static func holes(words: [Word], runs: [SilentRun], duration: Double) -> [AudioPiece] {
        segments(words: words, runs: runs, duration: duration).filter { if case .hole = $0.token { return true }; return false }
    }
}

/// Checked only when source/edit inputs change; rendering and hit testing read `value`.
/// Decisions, layout, selection, playhead and text overrides are intentionally not keys.
public struct PartitionCache: Sendable {
    private struct Input: Equatable, Sendable {
        var words: [Word]; var runs: [SilentRun]; var duration: Double; var audio: AnalyzedAudio?
        var splits: [Double]; var splitIDs: [Int]; var retainedPartRoots: Set<TokenID>
        var wordTimings: [Int: TimeSpan]; var gapTimings: [Int: TimeSpan]; var gapFragments: [Int: [TimeSpan]]
    }
    private var input: Input?
    public private(set) var value = ClipPartition(words: [], pieces: [])
    public private(set) var generation = 0
    public init() {}
    @discardableResult public mutating func resolve(clip: UUID, words: [Word], runs: [SilentRun], duration: Double, audio: AnalyzedAudio? = nil, edit: EditState) -> ClipPartition {
        let next = Input(words: words, runs: runs, duration: duration, audio: audio, splits: edit.splits[clip] ?? [], splitIDs: edit.splitIDs[clip] ?? [], retainedPartRoots: Set((edit.tokens[clip] ?? [:]).filter { ($0.key.partID ?? 1) <= 0 && $0.value.manual != nil }.keys), wordTimings: edit.wordTimings[clip] ?? [:], gapTimings: edit.gapTimings[clip] ?? [:], gapFragments: edit.gapFragments[clip] ?? [:])
        guard next != input else { return value }
        let timed = words.enumerated().map { i, word in next.wordTimings[i].map { Word(text: word.text, start: $0.start, end: $0.end) } ?? word }
        value = Partition.resolve(words: timed, runs: Partition.effectiveRuns(runs, clip: clip, edit: edit), duration: duration, audio: audio, gapFragments: next.gapFragments)
        value = UserSplits.subdivide(value, clip: clip, edit: edit)
        input = next; generation += 1; return value
    }
}
