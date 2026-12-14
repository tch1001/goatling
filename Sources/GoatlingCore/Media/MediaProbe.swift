import Foundation
import AVFoundation

public struct MediaProbe: Sendable {
    public init() {}
    public func probe(_ url: URL) async throws -> Clip {
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable) else { throw GoatlingError.invalid("This file is not playable: \(url.lastPathComponent)") }
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw GoatlingError.invalid("Audio-only files are not supported: \(url.lastPathComponent)")
        }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw GoatlingError.invalid("The clip has no duration.") }
        let (size, transform, fps, frame, formats) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate, .minFrameDuration, .formatDescriptions)
        let oriented = CGRect(origin: .zero, size: size).applying(transform)
        func even(_ x: Double) -> Int { max(2, Int((abs(x) / 2).rounded()) * 2) }
        let vfr = fps > 0 && frame.seconds > 0 && abs(Double(fps) - 1 / frame.seconds) / Double(fps) > 0.01
        let info = VideoInfo(naturalWidth: Int(size.width), naturalHeight: Int(size.height),
                             transform: [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty],
                             orientedWidth: even(oriented.width), orientedHeight: even(oriented.height), nominalFPS: Double(fps),
                             isVariableFrameRate: vfr, codec: formats.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "unknown",
                             minFrameDurationValue: frame.isNumeric ? frame.value : nil, minFrameDurationTimescale: frame.isNumeric ? frame.timescale : nil)
        var audioInfo: AudioInfo?
        if let audio = try await asset.loadTracks(withMediaType: .audio).first,
           let format = try await audio.load(.formatDescriptions).first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
            audioInfo = .init(sampleRate: asbd.mSampleRate, channels: Int(asbd.mChannelsPerFrame), codec: fourCC(asbd.mFormatID))
        }
        return Clip(displayName: url.lastPathComponent, media: try MediaResolver().reference(url), video: info, audio: audioInfo, duration: duration)
    }
}
private func fourCC(_ value: FourCharCode) -> String {
    String(bytes: [24,16,8,0].map { UInt8((value >> $0) & 0xff) }, encoding: .ascii) ?? String(value)
}
