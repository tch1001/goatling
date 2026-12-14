import Foundation

public enum WallDecoration: Sendable, Equatable { case hidden, line, grip }

/// View-only density policy. Exact shared edges count as one wall column.
public enum WallVisibility {
    public static let minimumSpacing = 3.0
    public static let automaticGripSpacing = 14.0
    public static let hoverRadius = 7.0

    public static func grabbable(_ grip: WallGrip, bodyHeight: Double) -> Bool {
        grip.clusterNeighborPixels >= minimumSpacing &&
            (!grip.stacked || bodyHeight * grip.bandFraction / 0.45 >= automaticGripSpacing)
    }
    public static func decoration(_ grip: WallGrip, pointerTime: Double?, scale: Double, bodyHeight: Double, dragging: Bool = false) -> WallDecoration {
        if dragging { return .grip }
        guard grip.neighborPixels >= minimumSpacing else { return .hidden }
        let near = pointerTime.map { time in
            time >= grip.clusterSpan.start - hoverRadius / max(0.001, scale) &&
                time <= grip.clusterSpan.end + hoverRadius / max(0.001, scale)
        } ?? false
        if near && grabbable(grip, bodyHeight: bodyHeight) { return .grip }
        guard grip.primary else { return .hidden }
        if grip.neighborPixels >= automaticGripSpacing && grabbable(grip, bodyHeight: bodyHeight) { return .grip }
        return .line
    }
    /// Measure the full label and the visible band, not just its offscreen source width.
    public static func fitsLabel(labelWidth: Double, visibleWidth: Double, padding: Double = 8) -> Bool {
        labelWidth.isFinite && visibleWidth >= labelWidth + padding
    }
}

public struct ScriptTag: Sendable, Equatable {
    /// Only pieces that individually pass their category's filter are included.
    public var pieces: [AudioPiece]
    public var tokens: Set<TokenID> { Set(pieces.map(\.token)) }
    public var start: Double { pieces.first?.span.start ?? 0 }
    public var duration: Double { pieces.reduce(0) { $0 + $1.span.duration } }
    public var hasPause: Bool { pieces.contains { if case .gap = $0.token.base { return true }; return false } }
    public var hasHole: Bool { pieces.contains { if case .hole = $0.token.base { return true }; return false } }
}
public enum ScriptItem: Sendable, Equatable {
    case word(AudioPiece), tag(ScriptTag)
}
public enum ScriptPresentation {
    /// Timing-proportional grapheme boundaries, not a claim of phoneme alignment.
    /// A very short part can own only its divider; no text is duplicated or lost.
    public static func characterRanges(text: String, parts: [AudioPiece]) -> [Range<Int>] {
        guard let first = parts.first, let last = parts.last else { return [] }
        let count = text.count, duration = max(1e-9, last.span.end - first.span.start)
        var cursor = 0
        return parts.enumerated().map { i, part in
            let end = i == parts.count - 1 ? count : min(count, max(cursor, Int((Double(count) * (part.span.end - first.span.start) / duration).rounded())))
            defer { cursor = end }
            return cursor..<end
        }
    }
    public static func shows(_ piece: AudioPiece, state: TokenState?, pauseCutoff: Double, showPauses: Bool, showHoles: Bool, showCuts: Bool = true) -> Bool {
        if !showCuts && state?.decision.isCut == true { return false }
        let manual = state?.manual != nil
        switch piece.token.base {
        case .word, .part: return true
        case .gap: return showPauses && (manual || piece.span.duration + 1e-9 >= pauseCutoff)
        case .hole: return showHoles && (manual || piece.span.duration + 1e-9 >= 0.4)
        }
    }
    /// Merge qualifying tags within an inter-word interval, never across a word
    /// (even if Hide cut will hide that word). Filtering never changes the partition.
    public static func items(pieces: [AudioPiece], states: [TokenID: TokenState], pauseCutoff: Double, showPauses: Bool, showHoles: Bool, showCuts: Bool = true) -> [ScriptItem] {
        var result: [ScriptItem] = [], tags: [AudioPiece] = []
        func flush() { if !tags.isEmpty { result.append(.tag(.init(pieces: tags))); tags = [] } }
        for piece in pieces {
            if case .word = piece.token.base {
                flush()
                if case .word(let previous) = result.last, previous.token.base == piece.token.base {
                    result[result.count - 1] = .word(.init(piece.token.base, .init(previous.span.start, piece.span.end)))
                } else { result.append(.word(.init(piece.token.base, piece.span))) }
            }
            else if shows(piece, state: TokenState.resolved(piece.token, in: states), pauseCutoff: pauseCutoff, showPauses: showPauses, showHoles: showHoles, showCuts: showCuts) { tags.append(piece) }
        }
        flush(); return result
    }
}

/// A timestamp belongs before the first visible content of a paragraph. Tags are
/// content too, so leading tags cannot cause a second, inline timestamp at word 0.
public struct ScriptParagraphStamp: Sendable {
    private var needsStamp = true
    public init() {}
    public mutating func whitespace(_ value: String) { if value.contains("\n") { needsStamp = true } }
    public mutating func beginContent() -> Bool {
        let result = needsStamp; needsStamp = false; return result
    }
}
