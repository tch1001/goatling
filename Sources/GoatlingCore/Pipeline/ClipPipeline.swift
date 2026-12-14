import Foundation
public enum OfflineStage: Sendable, Equatable { case noAudio, needsAnalysis, analyzed }
public struct ClipPipeline: Sendable {
    public init() {}
    public func analyze(clip: Clip, project: UUID, store: ProjectStore, threshold: Double?, progress: ProgressSink = { _, _ in }) async throws -> AnalyzedAudio {
        if let cached = try await store.loadAudio(project: project, clip: clip) {
            let expected = threshold ?? max(-55, min(-30, cached.analysis.noiseFloorDB + 10))
            if abs(cached.analysis.thresholdDB - expected) < 1e-6 { return cached }
            var updated = AudioAnalyzer.summarize(envelope: cached.envelope, duration: clip.duration, threshold: threshold, sourceHash: clip.media.fingerprint.quickHash)
            updated.analysis.chunks = cached.analysis.chunks
            try await store.saveAudio(updated, project: project, clip: clip.id)
            return updated
        }
        let result = try await AudioAnalyzer().analyze(clip, threshold: threshold, progress: progress)
        try await store.saveAudio(result, project: project, clip: clip.id)
        return result
    }
}
