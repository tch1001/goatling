import Foundation
import AVFoundation

public struct AudioChunkWriter: Sendable {
    public init() {}
    public func write(clip: Clip, chunk: ChunkPlan, to destination: URL) async throws {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: URL(fileURLWithPath: clip.media.path))
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw GoatlingError.invalid("No audio track.") }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: time(chunk.start), end: time(chunk.end))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false])
        guard reader.canAdd(output) else { throw GoatlingError.invalid("Cannot decode upload audio.") }; reader.add(output)
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).m4a")
        let writer = try AVAssetWriter(outputURL: temporary, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000])
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw GoatlingError.invalid("AAC encoding unavailable.") }; writer.add(input)
        defer { reader.cancelReading(); if writer.status == .writing { writer.cancelWriting() }; try? fm.removeItem(at: temporary) }
        guard writer.startWriting(), reader.startReading() else { throw writer.error ?? reader.error ?? GoatlingError.invalid("Cannot start AAC conversion.") }
        writer.startSession(atSourceTime: time(chunk.start))
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                guard writer.status == .writing else { throw writer.error ?? GoatlingError.invalid("AAC encoder stopped.") }
                guard ContinuousClock.now < deadline else { throw GoatlingError.invalid("AAC encoder stalled for 60 seconds.") }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard input.append(sample) else { throw writer.error ?? GoatlingError.invalid("AAC buffer rejected.") }
        }
        guard reader.status == .completed else { throw reader.error ?? GoatlingError.invalid("Audio decode interrupted.") }
        input.markAsFinished(); writer.endSession(atSourceTime: time(chunk.end))
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? GoatlingError.invalid("AAC conversion failed.") }
        if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: temporary) }
        else { try fm.moveItem(at: temporary, to: destination) }
    }
}
