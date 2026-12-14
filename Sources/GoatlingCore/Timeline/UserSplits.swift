import Foundation

public struct UserSplit: Equatable, Sendable {
    public var id: Int
    public var time: Double
}

/// Blade walls are source-anchored. A part is keyed by its base token and the wall
/// to its left; leading fragments use 0, -1, … . Wall IDs never depend on ordering.
public enum UserSplits {
    public static let minimum = 0.020
    /// Visual-only overlay during a drag; the released media plan still owns frame
    /// quantization. Remove stale hatching beneath parts before applying live walls.
    public static func previewCuts(_ planned: [TimeSpan], pieces: [AudioPiece], states: [TokenID: TokenState], rangeCuts: [TimeSpan] = []) -> [TimeSpan] {
        let parts = pieces.filter { $0.token.partID != nil }
        return RangeCuts.union(RangeCuts.subtract(parts.map(\.span), from: planned)
            + parts.filter { TokenState.resolved($0.token, in: states).decision.isCut }.map(\.span) + rangeCuts)
    }
    public static func walls(clip: UUID, edit: EditState) -> [UserSplit] {
        let times = edit.splits[clip] ?? [], ids = edit.splitIDs[clip] ?? []
        var used: Set<Int> = []
        var next = max(0, ids.max() ?? 0) + 1
        return times.enumerated().compactMap { i, time -> UserSplit? in
            guard time.isFinite else { return nil }
            var id = ids.indices.contains(i) ? ids[i] : i + 1
            if id <= 0 || used.contains(id) { id = next; next += 1 }
            used.insert(id)
            return .init(id: id, time: time)
        }.sorted { $0.time < $1.time }
    }
    private static func store(_ walls: [UserSplit], clip: UUID, edit: inout EditState) {
        let sorted = walls.sorted { $0.time < $1.time }
        edit.splits[clip] = sorted.isEmpty ? nil : sorted.map(\.time)
        edit.splitIDs[clip] = sorted.isEmpty ? nil : sorted.map(\.id)
    }
    public static func subdivide(_ partition: ClipPartition, clip: UUID, edit: EditState) -> ClipPartition {
        let walls = walls(clip: clip, edit: edit)
        guard !walls.isEmpty || edit.tokens[clip]?.keys.contains(where: { $0.partID != nil }) == true else { return partition }
        var fragments: [TokenID: Int] = [:], pieces: [AudioPiece] = []
        for piece in partition.pieces {
            let fragment = fragments[piece.token, default: 0]
            fragments[piece.token] = fragment + 1
            var cursor = piece.span.start, key = -fragment
            var parts: [AudioPiece] = []
            let begin = Partition.lowerBound(walls.count) { walls[$0].time >= cursor + minimum - 1e-9 }
            for wall in walls.dropFirst(begin) {
                if wall.time > piece.span.end - minimum + 1e-9 { break }
                guard wall.time - cursor >= minimum - 1e-9 else { continue }
                parts.append(.init(.part(piece.token, key), .init(cursor, wall.time)))
                cursor = wall.time; key = wall.id
            }
            if parts.isEmpty {
                let token = TokenID.part(piece.token, -fragment)
                pieces.append(edit.tokens[clip]?[token]?.manual != nil ? .init(token, piece.span) : piece)
            }
            else {
                parts.append(.init(.part(piece.token, key), .init(cursor, piece.span.end)))
                pieces += parts
            }
        }
        return .init(words: partition.words, pieces: pieces)
    }
    public static func canInsert(at time: Double, pieces: [AudioPiece]) -> Bool {
        time.isFinite && pieces.contains { time - $0.span.start >= minimum - 1e-9 && $0.span.end - time >= minimum - 1e-9 }
    }
    @discardableResult public static func insert(at time: Double, clip: UUID, pieces: [AudioPiece], edit: inout EditState) -> Int? {
        guard canInsert(at: time, pieces: pieces), let piece = pieces.first(where: { $0.span.start < time && $0.span.end > time }) else { return nil }
        var walls = walls(clip: clip, edit: edit)
        // Include dormant decisions so an old ID can never be recycled for a new wall.
        let id = max(walls.map(\.id).max() ?? 0, edit.tokens[clip]?.keys.compactMap(\.partID).max() ?? 0) + 1
        if let manual = edit.tokens[clip]?[piece.token]?.manual, piece.token.partID != nil {
            edit.tokens[clip, default: [:]][.part(piece.token.base, id)] = .init(manual: manual)
        }
        walls.append(.init(id: id, time: time)); store(walls, clip: clip, edit: &edit)
        return id
    }
    public static func wallID(at time: Double, clip: UUID, pieces: [AudioPiece], edit: EditState) -> Int? {
        walls(clip: clip, edit: edit).first { wall in
            abs(wall.time - time) < 1e-7 && pieces.contains { $0.token.partID == wall.id && abs($0.span.start - wall.time) < 1e-7 }
        }?.id
    }
    public static func move(id: Int, to time: Double, clip: UUID, pieces: [AudioPiece], edit: EditState) -> EditState {
        var walls = walls(clip: clip, edit: edit)
        guard time.isFinite, let i = walls.firstIndex(where: { $0.id == id }),
              let right = pieces.first(where: { $0.token.partID == id && abs($0.span.start - walls[i].time) < 1e-7 }),
              let left = pieces.last(where: { abs($0.span.end - walls[i].time) < 1e-7 }) else { return edit }
        var result = edit
        walls[i].time = min(right.span.end - minimum, max(left.span.start + minimum, time))
        store(walls, clip: clip, edit: &result)
        return result
    }
    public static func remove(id: Int, clip: UUID, pieces: [AudioPiece], edit: inout EditState) {
        var walls = walls(clip: clip, edit: edit)
        guard let wall = walls.first(where: { $0.id == id }) else { return }
        if let right = pieces.first(where: { $0.token.partID == id && abs($0.span.start - wall.time) < 1e-7 }),
           let left = pieces.last(where: { abs($0.span.end - wall.time) < 1e-7 && $0.token.base == right.token.base }) {
            let leftState = edit.state(clip: clip, token: left.token)
            let rightState = edit.state(clip: clip, token: right.token)
            let leftIndex = pieces.firstIndex(of: left) ?? 0
            var begin = leftIndex, end = leftIndex + 2
            while begin > 0 && pieces[begin - 1].token.base == left.token.base { begin -= 1 }
            while end < pieces.count && pieces[end].token.base == left.token.base { end += 1 }
            let remaining = end - begin > 2
            let otherFragments = pieces[..<begin].contains { $0.token.base == left.token.base } || pieces[end...].contains { $0.token.base == left.token.base }
            let merged = remaining || otherFragments ? left.token : left.token.base
            if leftState.decision.isCut != rightState.decision.isCut || leftState.manual != nil {
                edit.tokens[clip, default: [:]][merged, default: .init()].manual = leftState.decision.isCut ? .cut : .keep
            }
            edit.tokens[clip]?[right.token] = nil
            if merged != left.token { edit.tokens[clip]?[left.token] = nil }
        }
        walls.removeAll { $0.id == id }; store(walls, clip: clip, edit: &edit)
    }
}
