import Foundation
public struct TokenReference: Sendable, Hashable {
    public var clip: UUID
    public var token: TokenID
    public init(_ clip: UUID, _ token: TokenID) { self.clip = clip; self.token = token }
}
public enum EditorSelection {
    public static func overlapping(clip: UUID, range: TimeSpan, words: [Word], runs: [SilentRun]) -> Set<TokenReference> {
        var result = Set(words.enumerated().filter { $0.element.start < range.end && $0.element.end > range.start }.map { TokenReference(clip, .word($0.offset)) })
        result.formUnion(runs.enumerated().filter { $0.element.start < range.end && $0.element.end > range.start }.map { TokenReference(clip, .gap($0.offset)) })
        return result
    }
    public static func includingPauses(_ selected: Set<TokenReference>, transcripts: [UUID: ClipTranscript], audio: [UUID: AnalyzedAudio]) -> Set<TokenReference> {
        var result = selected
        for id in Set(selected.map(\.clip)) {
            let indices = selected.compactMap { ref -> Int? in if ref.clip == id, case .word(let i) = ref.token { return i }; return nil }
            guard let transcript = transcripts[id], let first = indices.min(), let last = indices.max(), transcript.words.indices.contains(first), transcript.words.indices.contains(last) else { continue }
            let a = transcript.words[first].start, b = transcript.words[last].end
            for (i, run) in (audio[id]?.analysis.runs ?? []).enumerated() where run.start >= a && run.end <= b { result.insert(.init(id, .gap(i))) }
        }
        return result
    }
}
