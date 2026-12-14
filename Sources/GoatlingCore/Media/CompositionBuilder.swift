import Foundation
import AVFoundation

public enum PlaybackMode: String, Sendable, CaseIterable { case cut = "Cleaned", original = "Original" }
/// The only AVFoundation objects shared across isolation boundaries: immutable copies.
public struct BuiltComposition: @unchecked Sendable {
    public let composition: AVComposition
    public let videoComposition: AVVideoComposition?
    public let audioMix: AVAudioMix?
    public let map: TimelineMap
    public let clipIDs: [UUID]
}
public struct CompositionBuilder: Sendable {
    public init() {}
    public func build(clips: [Clip], keepRanges: [[TimeSpan]]? = nil, canvas: Canvas = .matchFirstClip,
                      mode: PlaybackMode = .original, smooth: Bool = false) async throws -> BuiltComposition {
        let ranges = mode == .original ? clips.map { [TimeSpan(0, $0.duration)] } : (keepRanges ?? clips.map { [TimeSpan(0, $0.duration)] })
        if smooth && mode == .cut { return try await SmoothCompositionBuilder.build(clips: clips, ranges: ranges, canvas: canvas) }
        let map = TimelineMap(durations: clips.map(\.duration), keepRanges: ranges)
        let composition = AVMutableComposition()
        guard let first = clips.first?.video, map.outputDuration > 0 else {
            return BuiltComposition(composition: composition.copy() as! AVComposition, videoComposition: nil, audioMix: nil, map: map, clipIDs: clips.map(\.id))
        }
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw GoatlingError.invalid("Cannot create video track.") }
        var audioTracks: [(track: AVMutableCompositionTrack, clip: Int, start: CMTime, end: CMTime)] = []
        let uniform = canvas == .matchFirstClip && clips.allSatisfy {
            guard let v = $0.video else { return false }
            return v.orientedWidth == first.orientedWidth && v.orientedHeight == first.orientedHeight &&
                   v.transform == first.transform && abs(v.nominalFPS - first.nominalFPS) < 0.001
        }
        var instructions: [AVMutableVideoCompositionInstruction] = []
        let size: CGSize
        switch canvas {
        case .matchFirstClip: size = CGSize(width: first.orientedWidth, height: first.orientedHeight)
        case .fixed(let w, let h): size = CGSize(width: max(2, w / 2 * 2), height: max(2, h / 2 * 2))
        }
        var cursor = CMTime.zero
        for (index, clip) in clips.enumerated() {
            try Task.checkCancellation()
            guard ranges.indices.contains(index), !ranges[index].isEmpty else { continue }
            let asset = AVURLAsset(url: URL(fileURLWithPath: clip.media.path))
            guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first else { throw GoatlingError.missingMedia(clip.displayName) }
            let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first
            let videoBounds = try await sourceVideo.load(.timeRange)
            let audioBounds = try await sourceAudio?.load(.timeRange)
            let audioTrack = sourceAudio == nil ? nil : composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            let clipStart = cursor
            let requestedRanges = ranges[index].map { CMTimeRange(start: time($0.start), end: time($0.end)) }
            // Batch insertion avoids repeatedly rebuilding the edit list (quadratic with many cuts).
            func insert(_ requested: [CMTimeRange], from source: AVAssetTrack, bounds: CMTimeRange, into target: AVMutableCompositionTrack) throws {
                Self.pad(target, to: clipStart)
                if requested.allSatisfy({ $0.start >= bounds.start && $0.end <= bounds.end }) {
                    try target.insertTimeRanges(requested.map { NSValue(timeRange: $0) }, of: Array(repeating: source, count: requested.count), at: clipStart)
                } else {
                    var at = clipStart
                    for range in requested {
                        let part = CMTimeRangeGetIntersection(range, otherRange: bounds)
                        if part.duration > .zero {
                            let start = at + (part.start - range.start)
                            Self.pad(target, to: start)
                            try target.insertTimeRange(part, of: source, at: start)
                        }
                        at = at + range.duration
                        Self.pad(target, to: at)
                    }
                }
            }
            try insert(requestedRanges, from: sourceVideo, bounds: videoBounds, into: videoTrack)
            if let sourceAudio, let audioBounds, let audioTrack {
                try insert(requestedRanges, from: sourceAudio, bounds: audioBounds, into: audioTrack)
            }
            cursor = requestedRanges.reduce(cursor) { $0 + $1.duration }
            if let audioTrack { audioTracks.append((audioTrack, index, clipStart, cursor)) }
            // insertTimeRanges does not reliably preserve a gap beyond a track's end.
            // Materialize each clip's absent/short audio now, before the next insertion.
            for track in [videoTrack, audioTrack].compactMap({ $0 }) { Self.pad(track, to: cursor) }
            if !uniform, let info = clip.video, cursor > clipStart {
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.timeRange = CMTimeRange(start: clipStart, end: cursor)
                instruction.backgroundColor = CGColor(gray: 0, alpha: 1)
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
                layer.setTransform(Self.fit(info, into: size), at: clipStart)
                instruction.layerInstructions = [layer]
                instructions.append(instruction)
            }
        }
        // Keep empty audio/video tails explicit; otherwise short audio can shorten a reader's timeline.
        for track in [videoTrack] + audioTracks.map(\.track) {
            let end = track.timeRange.end
            if end < cursor { track.insertEmptyTimeRange(CMTimeRange(start: end, end: cursor)) }
        }
        var vc: AVVideoComposition?
        if uniform {
            videoTrack.preferredTransform = Self.transform(first)
        } else {
            let v = AVMutableVideoComposition()
            v.renderSize = size
            let fps = min(60, max(1, clips.compactMap { $0.video?.nominalFPS }.max() ?? 30))
            v.frameDuration = CMTime(seconds: 1 / fps, preferredTimescale: 600_000)
            v.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            v.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            v.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            v.instructions = instructions
            vc = v.copy() as? AVVideoComposition
        }
        var mix: AVAudioMix?
        var inputs: [AVAudioMixInputParameters] = []
        for entry in audioTracks {
            let parameters = AVMutableAudioMixInputParameters(track: entry.track)
            parameters.setVolume(0, at: entry.end)
            parameters.setVolume(1, at: entry.start)
            if entry.start > .zero { parameters.setVolume(0, at: .zero) }
            if mode == .cut && map.segments.count > 1 {
            // Inserting newest ramps first avoids AVFoundation's repeated timeline scans.
            // 500 segments: ~1.3 ms for ramps vs ~110 ms in chronological order on this Mac.
            for i in (1..<map.segments.count).reversed() {
                let previous = map.segments[i - 1], next = map.segments[i]
                // No fade within contiguous source media; every real edit boundary gets two 8 ms ramps.
                if previous.clipIndex == next.clipIndex && abs(previous.srcEnd - next.srcStart) < 1e-8 { continue }
                let boundary = next.outStart
                guard previous.clipIndex == entry.clip || next.clipIndex == entry.clip else { continue }
                let fadeOut = min(0.008, (previous.srcEnd - previous.srcStart) / 2)
                let fadeIn = min(0.008, (next.srcEnd - next.srcStart) / 2)
                if next.clipIndex == entry.clip { parameters.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: time(boundary), duration: time(fadeIn))) }
                if previous.clipIndex == entry.clip { parameters.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: time(boundary - fadeOut), duration: time(fadeOut))) }
            }
            }
            inputs.append(parameters)
        }
        if !inputs.isEmpty {
            let mutable = AVMutableAudioMix(); mutable.inputParameters = inputs
            mix = mutable.copy() as? AVAudioMix
        }
        return BuiltComposition(composition: composition.copy() as! AVComposition, videoComposition: vc,
                                audioMix: mix, map: map, clipIDs: clips.map(\.id))
    }
    static func transform(_ video: VideoInfo) -> CGAffineTransform {
        let t = video.transform
        guard t.count == 6 else { return .identity }
        return .init(a: t[0], b: t[1], c: t[2], d: t[3], tx: t[4], ty: t[5])
    }
    static func pad(_ track: AVMutableCompositionTrack, to end: CMTime) {
        let endOfTrack = track.segments.last?.timeMapping.target.end ?? .zero
        let current = endOfTrack.isNumeric ? endOfTrack : .zero
        if current < end { track.segments += [AVCompositionTrackSegment(timeRange: CMTimeRange(start: current, end: end))] }
    }
    static func fit(_ video: VideoInfo, into size: CGSize) -> CGAffineTransform {
        let pt = transform(video)
        let r = CGRect(x: 0, y: 0, width: video.naturalWidth, height: video.naturalHeight).applying(pt)
        let s = min(size.width / r.width, size.height / r.height)
        return pt.concatenating(.init(translationX: -r.minX, y: -r.minY))
            .concatenating(.init(scaleX: s, y: s))
            .concatenating(.init(translationX: (size.width - r.width * s) / 2, y: (size.height - r.height * s) / 2))
    }
}
func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600_000) }
