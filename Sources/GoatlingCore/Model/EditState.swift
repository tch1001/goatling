import Foundation

public enum TokenID: Hashable, Sendable, Codable {
    case word(Int), gap(Int), hole(HoleAnchor)
    indirect case part(TokenID, Int)
    public var base: TokenID { if case .part(let token, _) = self { return token.base }; return self }
    public var partID: Int? { if case .part(_, let id) = self { return id }; return nil }
    public var string: String {
        switch self {
        case .part(let base, let id): "p\(id):\(base.string)"
        case .word(let n): "w\(n)"
        case .gap(let n): "g\(n)"
        case .hole(.start): "h^"
        case .hole(.word(let n)): "hw\(n)"
        case .hole(.gap(let n)): "hg\(n)"
        }
    }
    public init?(string: String) {
        if string.hasPrefix("p") {
            let fields = string.dropFirst().split(separator: ":", maxSplits: 1)
            guard fields.count == 2, let id = Int(fields[0]), let base = TokenID(string: String(fields[1])), base.partID == nil else { return nil }
            self = .part(base, id); return
        }
        if string.hasPrefix("h") {
            let rest = String(string.dropFirst())
            if rest == "^" { self = .hole(.start); return }
            guard let inner = TokenID(string: rest) else { return nil }
            switch inner { case .word(let n): self = .hole(.word(n)); case .gap(let n): self = .hole(.gap(n)); case .hole, .part: return nil }
            return
        }
        guard let n = Int(string.dropFirst()), n >= 0 else { return nil }
        switch string.first { case "w": self = .word(n); case "g": self = .gap(n); default: return nil }
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        guard let token = Self(string: try c.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid token ID")
        }
        self = token
    }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(string) }
}
public enum CutSource: String, Codable, Sendable { case filler, silence, retake, llm, manual }
public enum ManualDecision: String, Codable, Sendable { case keep, cut }
public struct Mark: Codable, Sendable, Equatable {
    public var source: CutSource
    public var cut: Bool
    public var reason: String
    public var group: String?
    public var suppressed: Bool?
    public init(source: CutSource, cut: Bool, reason: String, group: String? = nil) {
        self.source = source; self.cut = cut; self.reason = reason; self.group = group
    }
}
public struct CutDecision: Codable, Sendable, Equatable {
    public var isCut: Bool
    public var source: CutSource?
    public var reason: String?
}
public struct TokenState: Codable, Sendable, Equatable {
    public var marks: [Mark]
    public var manual: ManualDecision?
    public var protectedByRetake: Bool?
    public init(marks: [Mark] = [], manual: ManualDecision? = nil) { self.marks = marks; self.manual = manual }
    enum CodingKeys: CodingKey { case marks, manual, protectedByRetake }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        marks = try c.decodeIfPresent([Mark].self, forKey: .marks) ?? []
        manual = try c.decodeIfPresent(ManualDecision.self, forKey: .manual)
        protectedByRetake = try c.decodeIfPresent(Bool.self, forKey: .protectedByRetake)
    }
    public var decision: CutDecision {
        if let manual { return .init(isCut: manual == .cut, source: .manual, reason: nil) }
        let m = marks.first(where: { $0.cut && $0.suppressed != true }) ?? marks.first(where: { $0.suppressed != true })
        return .init(isCut: m?.cut ?? false, source: m?.source, reason: m?.reason)
    }
    /// Parts inherit all detector marks and the base manual choice; only a part manual choice overrides it.
    public static func resolved(_ token: TokenID, in states: [TokenID: TokenState]) -> TokenState {
        guard token.partID != nil else { return states[token] ?? .init() }
        var state = states[token.base] ?? .init()
        if let manual = states[token]?.manual { state.manual = manual }
        return state
    }
    public mutating func toggle() {
        let next = !decision.isCut
        manual = next == marks.contains(where: { $0.cut && $0.suppressed != true }) ? nil : (next ? .cut : .keep)
    }
}
public struct EditState: Codable, Sendable, Equatable {
    public var tokens: [UUID: [TokenID: TokenState]]
    public var wordTimings: [UUID: [Int: TimeSpan]] = [:]
    /// Hand-moved pause edges (partition walls next to pauses).
    public var gapTimings: [UUID: [Int: TimeSpan]] = [:]
    /// Only needed when a pause has multiple fragments around protected speech and
    /// the user moves an interior fragment edge. IDs still refer to the original run.
    public var gapFragments: [UUID: [Int: [TimeSpan]]] = [:]
    /// Display-only corrections; original transcript and token identities remain immutable.
    public var wordText: [UUID: [Int: String]] = [:]
    /// Sorted source-time blade walls; IDs stay paired with positions when dragged.
    public var splits: [UUID: [Double]] = [:]
    public var splitIDs: [UUID: [Int]] = [:]
    public var layouts: [UUID: ScriptLayout] = [:]
    /// Free source-time ranges cut by hand, for audio that no word or pause token covers
    /// (e.g. an untranscribed mumble). Clip-local, sorted, non-overlapping.
    public var rangeCuts: [UUID: [TimeSpan]] = [:]
    public init(tokens: [UUID: [TokenID: TokenState]] = [:]) { self.tokens = tokens }
    enum CodingKeys: CodingKey { case tokens, wordTimings, gapTimings, layouts, rangeCuts, wordText, gapFragments, splits, splitIDs }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent([String: [String: TokenState]].self, forKey: .tokens) ?? [:]
        wordTimings = try c.decodeIfPresent([String: [Int: TimeSpan]].self, forKey: .wordTimings)?.reduce(into: [:]) { result, item in if let id = UUID(uuidString: item.key) { result[id] = item.value } } ?? [:]
        wordText = try c.decodeIfPresent([String: [Int: String]].self, forKey: .wordText)?.reduce(into: [:]) { result, item in if let id = UUID(uuidString: item.key) { result[id] = item.value } } ?? [:]
        layouts = try c.decodeIfPresent([String: ScriptLayout].self, forKey: .layouts)?.reduce(into: [:]) { result, item in if let id = UUID(uuidString: item.key) { result[id] = item.value } } ?? [:]
        gapTimings = try c.decodeIfPresent([String: [Int: TimeSpan]].self, forKey: .gapTimings)?.reduce(into: [:]) { result, item in if let id = UUID(uuidString: item.key) { result[id] = item.value } } ?? [:]
        gapFragments = try c.decodeIfPresent([String: [Int: [TimeSpan]]].self, forKey: .gapFragments)?.reduce(into: [:]) { result, item in if let id = UUID(uuidString: item.key) { result[id] = item.value } } ?? [:]
        rangeCuts = try c.decodeIfPresent([String: [TimeSpan]].self, forKey: .rangeCuts)?.reduce(into: [:]) { result, item in if let id = UUID(uuidString: item.key) { result[id] = item.value } } ?? [:]
        splits = try c.decodeIfPresent([String: [Double]].self, forKey: .splits)?.reduce(into: [:]) { result, item in if let id = UUID(uuidString: item.key) { result[id] = item.value } } ?? [:]
        splitIDs = try c.decodeIfPresent([String: [Int]].self, forKey: .splitIDs)?.reduce(into: [:]) { result, item in if let id = UUID(uuidString: item.key) { result[id] = item.value } } ?? [:]
        tokens = [:]
        for clip in splits.keys {
            let walls = UserSplits.walls(clip: clip, edit: self)
            splits[clip] = walls.map(\.time); splitIDs[clip] = walls.map(\.id)
        }
        tokens = [:]
        for (key, states) in raw {
            guard let id = UUID(uuidString: key) else { throw GoatlingError.invalid("Invalid clip ID in edits") }
            var decoded: [TokenID: TokenState] = [:]
            for (token, state) in states {
                guard let t = TokenID(string: token) else { throw GoatlingError.invalid("Invalid token ID in edits") }
                decoded[t] = state
            }
            tokens[id] = decoded
        }
    }
    public func state(clip: UUID, token: TokenID) -> TokenState { TokenState.resolved(token, in: tokens[clip] ?? [:]) }
    public func text(clip: UUID, word: Int, original: String) -> String {
        let value = wordText[clip]?[word]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? original : value
    }
    public mutating func setText(_ text: String, clip: UUID, word: Int) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        wordText[clip, default: [:]][word] = value.isEmpty ? nil : value
        if wordText[clip]?.isEmpty == true { wordText[clip] = nil }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let raw = Dictionary(uniqueKeysWithValues: tokens.map { id, states in
            (id.uuidString, Dictionary(uniqueKeysWithValues: states.map { ($0.key.string, $0.value) }))
        })
        try c.encode(raw, forKey: .tokens)
        if !splits.isEmpty { try c.encode(Dictionary(uniqueKeysWithValues: splits.map { ($0.key.uuidString, $0.value) }), forKey: .splits) }
        if !splitIDs.isEmpty { try c.encode(Dictionary(uniqueKeysWithValues: splitIDs.map { ($0.key.uuidString, $0.value) }), forKey: .splitIDs) }
        try c.encode(Dictionary(uniqueKeysWithValues: wordTimings.map { ($0.key.uuidString, $0.value) }), forKey: .wordTimings)
        try c.encode(Dictionary(uniqueKeysWithValues: layouts.map { ($0.key.uuidString, $0.value) }), forKey: .layouts)
        if !wordText.isEmpty { try c.encode(Dictionary(uniqueKeysWithValues: wordText.map { ($0.key.uuidString, $0.value) }), forKey: .wordText) }
        if !gapFragments.isEmpty { try c.encode(Dictionary(uniqueKeysWithValues: gapFragments.map { ($0.key.uuidString, $0.value) }), forKey: .gapFragments) }
        if !gapTimings.isEmpty { try c.encode(Dictionary(uniqueKeysWithValues: gapTimings.map { ($0.key.uuidString, $0.value) }), forKey: .gapTimings) }
        if !rangeCuts.isEmpty { try c.encode(Dictionary(uniqueKeysWithValues: rangeCuts.map { ($0.key.uuidString, $0.value) }), forKey: .rangeCuts) }
    }
}

public enum RangeCuts {
    /// Sorted union of spans, dropping empty ones.
    public static func union(_ spans: [TimeSpan]) -> [TimeSpan] {
        var result: [TimeSpan] = []
        for r in spans.sorted(by: { $0.start < $1.start }) where r.end > r.start {
            if let last = result.last, r.start <= last.end { result[result.count - 1].end = max(last.end, r.end) } else { result.append(r) }
        }
        return result
    }
    /// `spans` minus `holes`, keeping pieces at least `minimum` long.
    public static func subtract(_ holes: [TimeSpan], from spans: [TimeSpan], minimum: Double = 0) -> [TimeSpan] {
        var pieces = union(spans)
        for hole in holes where hole.end > hole.start {
            pieces = pieces.flatMap { piece -> [TimeSpan] in
                guard piece.start < hole.end && piece.end > hole.start else { return [piece] }
                var parts: [TimeSpan] = []
                if piece.start < hole.start { parts.append(.init(piece.start, hole.start)) }
                if piece.end > hole.end { parts.append(.init(hole.end, piece.end)) }
                return parts
            }
        }
        return pieces.filter { $0.duration >= minimum - 1e-9 }
    }
}
