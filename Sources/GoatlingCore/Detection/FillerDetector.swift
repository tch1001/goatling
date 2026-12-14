import Foundation
public enum FillerDetector {
    public static func always(_ text: String, settings: CleanupSettings) -> Bool {
        let value = TextNormalizer.normalize(text)
        if settings.neverFillers.map(TextNormalizer.normalize).contains(value) { return false }
        return settings.alwaysFillers.map(TextNormalizer.normalize).contains(value) || value.range(of: "^(u+h*m+|u+h+|e+r+m*|h+m+|m+h*m+)$", options: .regularExpression) != nil
    }
    public static func marks(words: [Word], runs: [SilentRun], settings: CleanupSettings) -> [TokenID: Mark] {
        guard settings.cutFillers else { return [:] }
        var marks: [TokenID: Mark] = [:]
        let normalized = words.map { TextNormalizer.normalize($0.text) }
        for (i, word) in words.enumerated() where always(word.text, settings: settings) {
            marks[.word(i)] = .init(source: .filler, cut: true, reason: normalized[i])
        }
        let phrases = settings.contextualFillers.map { $0.split(whereSeparator: \.isWhitespace).map { TextNormalizer.normalize(String($0)) } }.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        for phrase in phrases where phrase.count <= words.count {
            for i in 0...(words.count - phrase.count) {
                let end = i + phrase.count - 1
                guard Array(normalized[i...end]) == phrase, (i...end).allSatisfy({ marks[.word($0)] == nil }), !phrase.contains(where: { settings.neverFillers.contains($0) }) else { continue }
                let before = i == 0 || TextNormalizer.punctuation(words[i - 1].text) || runs.contains { $0.duration >= 0.15 && $0.end <= words[i].start + 0.05 && $0.end >= (i > 0 ? words[i - 1].end : 0) }
                let after = TextNormalizer.punctuation(words[end].text) || runs.contains { $0.duration >= 0.15 && $0.start >= words[end].end - 0.05 && $0.start <= (end + 1 < words.count ? words[end + 1].start : words[end].end + 0.2) }
                let sentenceStart = i == 0 || TextNormalizer.sentenceEnd(words[i - 1].text)
                let restricted = phrase.count == 1 && ["so", "well", "right"].contains(phrase[0])
                let cut = before && after && (!restricted || sentenceStart)
                for j in i...end { marks[.word(j)] = .init(source: .filler, cut: cut, reason: (cut ? "" : "maybe filler: ") + phrase.joined(separator: " ")) }
            }
        }
        return marks
    }
}
