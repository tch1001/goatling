import Foundation
// Immutable per-clip transcript artifacts; word indices are stable decision identities.
public struct Word: Codable, Sendable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double
    public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}
public struct Segment: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var firstWord: Int
    public var wordCount: Int
    public var avgLogProb: Double?
    public var noSpeechProb: Double?
}
/// Assembly v2 never drops words merely for tied timestamps or a quiet interior.
public struct TranscriptAssemblyMetadata: Codable, Sendable, Equatable {
    public var version = 2
    public var inputWords: Int
    public var overlapDuplicatesRemoved: Int
    public var hallucinatedTailRemoved: Int
    public var timestampsRepaired: Int
    public var removedWords: Int { overlapDuplicatesRemoved + hallucinatedTailRemoved }
    public func encode(to encoder: any Encoder) throws {
        enum Key: CodingKey { case version, inputWords, overlapDuplicatesRemoved, hallucinatedTailRemoved, timestampsRepaired, removedWords }
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(version, forKey: .version); try c.encode(inputWords, forKey: .inputWords)
        try c.encode(overlapDuplicatesRemoved, forKey: .overlapDuplicatesRemoved); try c.encode(hallucinatedTailRemoved, forKey: .hallucinatedTailRemoved)
        try c.encode(timestampsRepaired, forKey: .timestampsRepaired); try c.encode(removedWords, forKey: .removedWords)
    }
}
public struct ClipTranscript: Codable, Sendable, Equatable {
    public var schemaVersion = 1
    public var clipID: UUID
    public var source: MediaRef
    public var params: TranscriptionParams
    public var words: [Word]
    public var segments: [Segment]
    public var assembly: TranscriptAssemblyMetadata?
    public init(clipID: UUID, source: MediaRef, params: TranscriptionParams = .init(), words: [Word] = [], segments: [Segment] = []) {
        self.clipID = clipID; self.source = source; self.params = params; self.words = words; self.segments = segments
    }
}
