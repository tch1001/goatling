import Foundation
/// Whitespace anchored to immutable word indices / grapheme offsets. No transcript text is stored.
public struct ScriptLayout: Codable, Sendable, Equatable {
    public var before: [Int: String] = [:]
    public var inside: [Int: [Int: String]] = [:]
    public init() {}
    enum CodingKeys: CodingKey { case before, inside }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        before = try values.decodeIfPresent([Int: String].self, forKey: .before) ?? [:]
        inside = try values.decodeIfPresent([Int: [Int: String]].self, forKey: .inside) ?? [:]
        guard before.allSatisfy({ $0.key >= 0 && Self.allows($0.value) }),
              inside.allSatisfy({ $0.key >= 0 && $0.value.allSatisfy { $0.key > 0 && Self.allows($0.value) } }) else { throw GoatlingError.invalid("Script layout contains non-whitespace content or invalid word anchors.") }
    }
    public static func allows(_ text: String) -> Bool { text.allSatisfy { $0 == " " || $0 == "\n" } }
    public func separator(before index: Int, words: [Word]) -> String {
        if let explicit = before[index] { return explicit }
        guard index > 0, index < words.count else { return "" }
        if TextNormalizer.sentenceEnd(words[index - 1].text) && (words[index].start - words[index - 1].end > 0.8 || Int(words[index].start / 20) != Int(words[index - 1].start / 20)) { return "\n\n" }
        return " "
    }
    public mutating func set(_ whitespace: String, word: Int, offset: Int) throws {
        guard Self.allows(whitespace), word >= 0, offset >= 0 else { throw GoatlingError.invalid("Layout accepts spaces and newlines only.") }
        if offset == 0 { before[word] = whitespace } else { inside[word, default: [:]][offset] = whitespace }
    }
}
public enum ManualTiming {
    /// Adjacent words share a handle; a pause-facing handle changes only its word.
    public static func trim(words: [Word], overrides: [Int: TimeSpan], word: Int, leading: Bool, to value: Double, duration: Double) -> [Int: TimeSpan] {
        guard words.indices.contains(word), value.isFinite else { return overrides }
        var result = overrides
        let w = words[word], minimum = 0.01
        if leading {
            let adjacent = word > 0 && abs(words[word - 1].end - w.start) <= 0.04
            let low = word > 0 ? (adjacent ? words[word - 1].start + minimum : words[word - 1].end) : 0
            let at = max(low, min(w.end - minimum, value))
            result[word] = .init(at, w.end)
            if adjacent { result[word - 1] = .init(words[word - 1].start, at) }
        } else {
            let adjacent = word + 1 < words.count && abs(words[word + 1].start - w.end) <= 0.04
            let high = word + 1 < words.count ? (adjacent ? words[word + 1].end - minimum : words[word + 1].start) : duration
            let at = min(high, max(w.start + minimum, value))
            result[word] = .init(w.start, at)
            if adjacent { result[word + 1] = .init(at, words[word + 1].end) }
        }
        return result
    }
}
