import Foundation

public struct WallEdge: Sendable, Equatable {
    public var token: TokenID
    public var leading: Bool
    public var span: TimeSpan
    public var time: Double { leading ? span.start : span.end }
    public init(token: TokenID, leading: Bool, span: TimeSpan) { self.token = token; self.leading = leading; self.span = span }
}
public struct WallGrip: Sendable, Equatable {
    public var edges: [WallEdge]
    public var splitID: Int? = nil
    public var time: Double
    public var yFraction: Double
    public var bandFraction: Double = 0.15
    public var neighborPixels = Double.infinity
    public var clusterNeighborPixels = Double.infinity
    public var clusterSpan = TimeSpan(0, 0)
    public var primary = true
    public var stacked: Bool
    public var shared: Bool { edges.count > 1 }
}
public enum PartitionWalls {
    /// Individual edges occupy separate vertical bands. Exact shared walls additionally
    /// have a central, filled grip that moves both sides; their hollow grips split them.
    public static func layout(_ pieces: [AudioPiece], scale: Double, proximity: Double = 7) -> [WallGrip] {
        var edges: [WallEdge] = []
        for (index, piece) in pieces.enumerated() {
            if case .hole = piece.token.base {
                if index > 0, piece.token.partID != nil, pieces[index - 1].token.base == piece.token.base {
                    edges.append(.init(token: piece.token, leading: true, span: piece.span))
                }
                if index + 1 < pieces.count, pieces[index + 1].token.partID != nil, pieces[index + 1].token.base == piece.token.base {
                    edges.append(.init(token: piece.token, leading: false, span: piece.span))
                }
                continue
            }
            edges.append(.init(token: piece.token, leading: true, span: piece.span))
            edges.append(.init(token: piece.token, leading: false, span: piece.span))
        }
        edges.sort { $0.time == $1.time ? (!$0.leading && $1.leading) : $0.time < $1.time }
        var result: [WallGrip] = [], i = 0
        while i < edges.count {
            var end = i + 1
            while end < edges.count, (edges[end].time - edges[i].time) * scale <= proximity { end += 1 }
            let cluster = Array(edges[i..<end])
            var grips = cluster.map { WallGrip(edges: [$0], time: $0.time, yFraction: 0.5, stacked: cluster.count > 1) }
            if cluster.count > 1 {
                var n = 0
                while n < cluster.count {
                    var m = n + 1
                    while m < cluster.count, abs(cluster[m].time - cluster[n].time) < 1e-7 { m += 1 }
                    if m - n > 1 {
                        let members = Array(cluster[n..<m])
                        let split = members.first { $0.leading && ($0.token.partID ?? 0) > 0 }
                        let isSplit = split != nil && members.allSatisfy { $0.token.base == split?.token.base }
                        if isSplit { grips.removeAll { abs($0.time - cluster[n].time) < 1e-7 } }
                        var grip = WallGrip(edges: members, time: cluster[n].time, yFraction: 0.5, stacked: true)
                        if isSplit { grip.splitID = split?.token.partID }
                        grips.insert(grip, at: min(grips.count, n + 1))
                    }
                    n = m
                }
                for j in grips.indices { grips[j].yFraction = Double(j + 1) / Double(grips.count + 1); grips[j].bandFraction = 0.45 / Double(grips.count + 1) }
            }
            for j in grips.indices { grips[j].clusterSpan = .init(cluster[0].time, cluster[cluster.count - 1].time) }
            result += grips; i = end
        }
        result.sort { $0.time < $1.time }
        var columns: [Range<Int>] = [], begin = 0
        while begin < result.count {
            var end = begin + 1
            while end < result.count, abs(result[end].time - result[begin].time) < 1e-7 { end += 1 }
            columns.append(begin..<end); begin = end
        }
        for (n, column) in columns.enumerated() {
            let time = result[column.lowerBound].time
            let left = n > 0 ? (time - result[columns[n - 1].lowerBound].time) * scale : Double.infinity
            let right = n + 1 < columns.count ? (result[columns[n + 1].lowerBound].time - time) * scale : Double.infinity
            let primary = column.first { result[$0].shared } ?? column.lowerBound
            for j in column { result[j].neighborPixels = min(left, right); result[j].primary = j == primary }
        }
        begin = 0
        while begin < result.count {
            var end = begin + 1
            while end < result.count, result[end].clusterSpan == result[begin].clusterSpan { end += 1 }
            let nearest = result[begin..<end].map(\.neighborPixels).min() ?? .infinity
            for j in begin..<end { result[j].clusterNeighborPixels = nearest }
            begin = end
        }
        return result
    }
    /// Grips must be sorted by time for binary search. Both axes participate, including
    /// at low zoom: the nearest x edge must never steal another edge's vertical band.
    public static func hit(_ grips: [WallGrip], time: Double, yFraction: Double, scale: Double, height: Double, tolerance: Double = 7) -> WallGrip? {
        let begin = Partition.lowerBound(grips.count) { grips[$0].time >= time - tolerance / max(0.001, scale) }
        var i = begin, best: WallGrip?, distance = Double.infinity
        while i < grips.count, grips[i].time <= time + tolerance / max(0.001, scale) {
            let grip = grips[i], dx = abs(grip.time - time) * scale, dy = abs(grip.yFraction - yFraction) * height
            let verticalTolerance = grip.stacked ? min(10, height * grip.bandFraction) : 12
            if dx <= tolerance, dy <= verticalTolerance, dx * dx + dy * dy < distance {
                best = grip; distance = dx * dx + dy * dy
            }
            i += 1
        }
        return best
    }
    /// One drag applies to a frozen partition and edit snapshot, preventing cumulative
    /// drift. Freeze stationary neighbours when splitting so their raw Whisper spans
    /// cannot expand back into the newly opened hole on the next partition pass.
    public static func move(clip: UUID, pieces: [AudioPiece], members: [WallEdge], from: Double, to value: Double, duration: Double, edit: EditState) -> EditState {
        guard value.isFinite, !members.isEmpty else { return edit }
        if let id = UserSplits.wallID(at: from, clip: clip, pieces: pieces, edit: edit) {
            return UserSplits.move(id: id, to: value, clip: clip, pieces: pieces, edit: edit)
        }
        if pieces.contains(where: { $0.token.partID != nil }) {
            var base: [AudioPiece] = []
            for piece in pieces {
                if let last = base.last, last.token == piece.token.base, abs(last.span.end - piece.span.start) < 1e-7 {
                    base[base.count - 1].span.end = piece.span.end
                } else { base.append(.init(piece.token.base, piece.span)) }
            }
            let edges = members.compactMap { edge -> WallEdge? in
                guard let piece = base.first(where: { $0.token == edge.token.base && $0.span.start <= edge.span.start && $0.span.end >= edge.span.end }) else { return nil }
                return .init(token: piece.token, leading: edge.leading, span: piece.span)
            }
            var target = value
            for edge in members where edge.token.partID != nil {
                if edge.leading { target = min(target, edge.span.end - UserSplits.minimum) }
                else { target = max(target, edge.span.start + UserSplits.minimum) }
            }
            return move(clip: clip, pieces: base, members: edges, from: from, to: target, duration: duration, edit: edit)
        }
        let solid = pieces.filter { if case .hole = $0.token { return false }; return true }
        var low = 0.0, high = duration
        for piece in solid {
            if let edge = members.first(where: { $0.token == piece.token && $0.span == piece.span }) {
                let minimum: Double = { if case .word = piece.token { return min(Partition.minimumWord, piece.span.duration) }; return min(0.01, piece.span.duration) }()
                if edge.leading { high = min(high, piece.span.end - minimum) } else { low = max(low, piece.span.start + minimum) }
            } else {
                if piece.span.end <= from + 1e-7 { low = max(low, piece.span.end) }
                if piece.span.start >= from - 1e-7 { high = min(high, piece.span.start) }
            }
        }
        let at = low <= high ? min(high, max(low, value)) : from
        guard abs(at - from) > 1e-9 else { return edit }
        var result = edit
        func set(_ token: TokenID, _ span: TimeSpan, replacing original: TimeSpan) {
            switch token {
            case .word(let i): result.wordTimings[clip, default: [:]][i] = span
            case .gap(let i):
                let fragments = solid.filter { $0.token == token }.map(\.span)
                if fragments.count > 1 || edit.gapFragments[clip]?[i] != nil {
                    var updated = result.gapFragments[clip]?[i] ?? fragments
                    if let index = updated.firstIndex(of: original) { updated[index] = span }
                    result.gapFragments[clip, default: [:]][i] = updated
                } else { result.gapTimings[clip, default: [:]][i] = span }
            case .hole, .part: break
            }
        }
        for piece in solid where !members.contains(where: { $0.token == piece.token }) {
            if abs(piece.span.start - from) < 1e-7 || abs(piece.span.end - from) < 1e-7 { set(piece.token, piece.span, replacing: piece.span) }
        }
        for edge in members { set(edge.token, edge.leading ? .init(at, edge.span.end) : .init(edge.span.start, at), replacing: edge.span) }
        return result
    }
    public static func label(edge: WallEdge, pieces: [AudioPiece], words: [Word]) -> String {
        let at = edge.time
        let left = pieces.last { $0.span.start < at - 1e-8 && $0.span.end >= at - 1e-8 }
        let right = pieces.first { $0.span.start <= at + 1e-8 && $0.span.end > at + 1e-8 }
        func describe(_ piece: AudioPiece?) -> String {
            guard let piece else { return "clip edge" }
            var name: String
            switch piece.token.base {
            case .word(let i): name = words.indices.contains(i) ? "word ‘\(words[i].text)’" : "word"
            case .gap: name = "pause"
            case .hole: name = "untranscribed"
            case .part: name = "piece"
            }
            if piece.token.partID != nil {
                let siblings = pieces.filter { $0.token.base == piece.token.base }
                let number = (siblings.firstIndex(of: piece) ?? 0) + 1
                name += " (part \(number))"
            }
            return name + String(format: " %.3f s", piece.span.duration)
        }
        let ms = max(0, Int((at * 1000).rounded()))
        return describe(left) + " | " + describe(right) + String(format: "\n%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
