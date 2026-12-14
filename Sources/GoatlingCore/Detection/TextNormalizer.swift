import Foundation
public enum TextNormalizer {
    public static func normalize(_ text: String) -> String {
        String(text.lowercased().replacingOccurrences(of: "’", with: "'").unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" })
    }
    public static func sentenceEnd(_ text: String) -> Bool { text.last.map { ".?!".contains($0) } ?? false }
    public static func punctuation(_ text: String) -> Bool { sentenceEnd(text) || text.hasSuffix(",") }
    public static func lcs(_ a: [String], _ b: [String]) -> Int {
        var row = Array(repeating: 0, count: b.count + 1)
        for x in a {
            var previous = 0
            for j in b.indices {
                let saved = row[j + 1]
                row[j + 1] = x == b[j] ? previous + 1 : max(row[j], row[j + 1]); previous = saved
            }
        }
        return row[b.count]
    }
}
