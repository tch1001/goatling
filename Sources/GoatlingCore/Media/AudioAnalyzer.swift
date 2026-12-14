import Foundation
import AVFoundation

public struct AudioAnalyzer: Sendable {
    public init() {}
    public func analyze(_ clip: Clip, threshold: Double? = nil, progress: ProgressSink = { _, _ in }) async throws -> AnalyzedAudio {
        let asset = AVURLAsset(url: URL(fileURLWithPath: clip.media.path))
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw GoatlingError.invalid("No audio track.") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw GoatlingError.invalid("Cannot decode the audio track.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? GoatlingError.invalid("Cannot start audio analysis.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var accumulator = EnergyEnvelope(duration: clip.duration)
        var lastProgress = -1.0
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var data = Data(count: length)
            let status = data.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { throw GoatlingError.invalid("Unreadable PCM buffer (\(status)).") }
            let timestamp = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            data.withUnsafeBytes { accumulator.append($0.bindMemory(to: Int16.self), at: timestamp) }
            let fraction = min(1, max(0, timestamp / clip.duration))
            if fraction - lastProgress >= 0.025 { progress(fraction, "Analyzing audio"); lastProgress = fraction }
        }
        try Task.checkCancellation()
        guard reader.status == .completed else { throw reader.error ?? GoatlingError.invalid("Audio decoding did not finish.") }
        let envelope = accumulator.finish()
        progress(1, "Audio analyzed")
        return Self.summarize(envelope: envelope, duration: clip.duration, threshold: threshold, sourceHash: clip.media.fingerprint.quickHash)
    }
    public static func summarize(envelope: [UInt8], duration: Double, threshold: Double? = nil, sourceHash: String? = nil) -> AnalyzedAudio {
        let sorted = envelope.sorted()
        let noise = sorted.isEmpty ? -100 : Double(sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.1))]) - 100
        let level = threshold ?? max(-55, min(-30, noise + 10))
        let runs = silentRuns(envelope: envelope, duration: duration, threshold: level)
        let chunks = chunkPlan(duration: duration, runs: runs, envelope: envelope)
        return .init(analysis: .init(frameCount: envelope.count, noiseFloorDB: noise, thresholdDB: level, runs: runs, chunks: chunks, sourceHash: sourceHash), envelope: envelope)
    }
    public static func silentRuns(envelope: [UInt8], duration: Double, threshold: Double, hop: Double = 0.01) -> [SilentRun] {
        var result: [SilentRun] = []
        var start: Int?, burstStart: Int?
        let burstFrames = max(1, Int((0.04 / hop).rounded()))
        func append(_ a: Int, _ b: Int) {
            let begin = Double(a) * hop, end = min(duration, Double(b) * hop)
            if end - begin >= 0.15 - 1e-9 { result.append(.init(start: begin, end: end)) }
        }
        for (i, value) in envelope.enumerated() {
            if Double(value) - 100 < threshold {
                if start == nil { start = i }; burstStart = nil
            } else if let a = start {
                if burstStart == nil { burstStart = i }
                if i - burstStart! + 1 >= burstFrames { append(a, burstStart!); start = nil; burstStart = nil }
            }
        }
        if let start { append(start, envelope.count) }
        return result
    }
    public static func chunkPlan(duration: Double, runs: [SilentRun], envelope: [UInt8], hop: Double = 0.01) -> [ChunkPlan] {
        guard duration > 0 else { return [] }
        var result: [ChunkPlan] = [], start = 0.0
        while duration - start > 720 {
            let candidates = runs.filter { let mid = ($0.start + $0.end) / 2; return mid >= start + 480 && mid <= start + 720 }
            var end: Double
            if let run = candidates.max(by: { $0.duration < $1.duration }) { end = (run.start + run.end) / 2 }
            else {
                let lo = min(envelope.count, Int((start + 480) / hop)), hi = min(envelope.count, Int((start + 720) / hop) + 1)
                if lo < hi, let index = (lo..<hi).min(by: { envelope[$0] < envelope[$1] }) { end = Double(index) * hop }
                else { end = start + 720 }
            }
            end = min(start + 720, max(start + 1, end))
            result.append(.init(index: result.count, start: start, end: end)); start = end
        }
        result.append(.init(index: result.count, start: start, end: duration))
        return result
    }
}
