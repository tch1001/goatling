import Foundation
public struct RetakeGroup: Sendable, Equatable {
    public var id: String
    public var takes: [[Int]]
}
public struct RetakeResult: Sendable {
    public var marks: [TokenID: Mark]
    public var groups: [RetakeGroup]
}
public enum RetakeDetector {
    public static func phrases(words: [Word], runs: [SilentRun], settings: CleanupSettings = .init()) -> [[Int]] {
        var phrases: [[Int]] = [], current: [Int] = []
        for i in words.indices {
            if let previous = current.last, runs.contains(where: { $0.duration >= 0.35 && $0.start >= words[previous].end - 0.05 && $0.end <= words[i].start + 0.05 }) {
                phrases.append(current); current = []
            }
            if !FillerDetector.always(words[i].text, settings: settings) { current.append(i) }
            if TextNormalizer.sentenceEnd(words[i].text), !current.isEmpty { phrases.append(current); current = [] }
        }
        if !current.isEmpty { phrases.append(current) }
        return phrases
    }
    public static func detect(words: [Word], runs: [SilentRun], settings: CleanupSettings) -> RetakeResult {
        guard settings.cutRetakes else { return .init(marks: [:], groups: []) }
        var marks: [TokenID: Mark] = [:]
        let indices = words.indices.filter { !FillerDetector.always(words[$0].text, settings: settings) }
        let tokens = indices.map { TextNormalizer.normalize(words[$0].text) }
        let allowed = Set(["that", "had", "very", "really", "no", "yeah", "bye", "ha", "so", "far", "more", "again", "is", "do"])
        for i in tokens.indices {
            let maxN = min(8, (tokens.count - i) / 2)
            guard maxN > 0 else { continue }
            if let n = (1...maxN).reversed().first(where: { Array(tokens[i..<(i + $0)]) == Array(tokens[(i + $0)..<(i + 2 * $0)]) }) {
                let cut = n > 1 || (tokens[i].count <= 4 && !allowed.contains(tokens[i]))
                // Single-word allow-list repetitions remain flagged, never automatic.
                for j in i..<(i + n) { marks[.word(indices[j])] = .init(source: .retake, cut: cut, reason: "repeated: " + tokens[i..<(i + n)].joined(separator: " ")) }
            }
        }
        let phrases = phrases(words: words, runs: runs, settings: settings)
        var parent = Array(phrases.indices), reasons: [Int: String] = [:]
        func root(_ index: Int) -> Int { var n = index; while parent[n] != n { n = parent[n] }; return n }
        for i in phrases.indices {
            let a = phrases[i].map { TextNormalizer.normalize(words[$0].text) }
            guard i + 1 < phrases.count else { continue }
            for j in (i + 1)...min(i + 3, phrases.count - 1) {
                guard words[phrases[j][0]].start - words[phrases[i].last!].end <= 30 else { break }
                let b = phrases[j].map { TextNormalizer.normalize(words[$0].text) }
                var prefix = 0
                while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
                let tail = words[phrases[i].last!].text
                let abandoned = tail.hasSuffix("...") || tail.hasSuffix("…") ||
                    (!TextNormalizer.sentenceEnd(tail) && words[phrases[j][0]].start - words[phrases[i].last!].end >= 0.35)
                let shared = Set(a).intersection(Set(b.prefix(a.count + 3))).count
                let shortRestart = j == i + 1 && (2...5).contains(a.count) && prefix >= 1 && abandoned &&
                    b.count > a.count && shared >= max(2, a.count - 1)
                let falseStart = shortRestart || (a.count <= 8 && prefix >= 2 && a.count - prefix <= 1 && b.count > prefix && (!TextNormalizer.sentenceEnd(tail) || tail.hasSuffix("...") || tail.hasSuffix("…")))
                let truncated = Array(b.prefix(a.count + 3))
                let similarity = Double(2 * TextNormalizer.lcs(a, truncated)) / Double(max(1, a.count + truncated.count))
                let ratio = Double(min(a.count, b.count)) / Double(max(1, max(a.count, b.count)))
                let repeated = a.count >= 4 && ratio >= 0.5
                if falseStart || (repeated && similarity >= settings.retakeSimilarity) {
                    parent[root(i)] = root(j)
                    reasons[i] = falseStart ? "false start of w\(phrases[j][0])" : "earlier take of w\(phrases[j][0])"
                } else if repeated && similarity >= 0.6 {
                    for word in phrases[i] where marks[.word(word)]?.cut != true { marks[.word(word)] = .init(source: .retake, cut: false, reason: "possible earlier take of w\(phrases[j][0])") }
                }
            }
        }
        let groups = Dictionary(grouping: phrases.indices, by: root).values.filter { $0.count > 1 }.sorted { $0[0] < $1[0] }
        var resultGroups: [RetakeGroup] = []
        for members in groups {
            let first = members.first!, last = members.last!, id = "r\(phrases[first][0])"
            var removed = Set(members.dropLast().flatMap { phrases[$0] })
            let between = ((first + 1)..<last).filter { !members.contains($0) }.flatMap { phrases[$0] }
            if between.count <= 12 { removed.formUnion(between) }
            let elapsed = removed.map { words[$0].end }.max()! - removed.map { words[$0].start }.min()!
            for word in removed {
                let phraseIndex = members.first { phrases[$0].contains(word) }
                marks[.word(word)] = .init(source: .retake, cut: elapsed <= 45, reason: phraseIndex.flatMap { reasons[$0] } ?? "between takes", group: id)
            }
            // Stutter detection must never override the group's final complete take.
            for word in phrases[last] { marks[.word(word)] = nil }
            resultGroups.append(.init(id: id, takes: members.map { phrases[$0] }))
        }
        return .init(marks: marks, groups: resultGroups)
    }
}
