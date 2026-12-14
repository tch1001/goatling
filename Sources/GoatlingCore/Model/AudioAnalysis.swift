import Foundation
public struct SilentRun: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var duration: Double { end - start }
    public init(start: Double, end: Double) { self.start = start; self.end = end }
}
public struct ChunkPlan: Codable, Sendable, Equatable {
    public var index: Int
    public var start: Double
    public var end: Double
    public init(index: Int, start: Double, end: Double) { self.index = index; self.start = start; self.end = end }
}
public struct ClipAudioAnalysis: Codable, Sendable, Equatable {
    public var schemaVersion = 1
    public var hop: Double
    public var frameCount: Int
    public var noiseFloorDB: Double
    public var thresholdDB: Double
    public var runs: [SilentRun]
    public var chunks: [ChunkPlan]
    public var sourceHash: String?
    public init(hop: Double = 0.01, frameCount: Int, noiseFloorDB: Double, thresholdDB: Double, runs: [SilentRun], chunks: [ChunkPlan], sourceHash: String? = nil) {
        self.hop = hop; self.frameCount = frameCount; self.noiseFloorDB = noiseFloorDB; self.thresholdDB = thresholdDB
        self.runs = runs; self.chunks = chunks; self.sourceHash = sourceHash
    }
}
public struct AnalyzedAudio: Sendable, Equatable {
    public var analysis: ClipAudioAnalysis
    public var envelope: [UInt8]
    public init(analysis: ClipAudioAnalysis, envelope: [UInt8]) { self.analysis = analysis; self.envelope = envelope }
}
