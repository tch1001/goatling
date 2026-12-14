import Foundation
import AVFoundation

/// Two alternating video tracks overlap kept material by three frames. Preview,
/// export and SRT share the resulting map; no discarded speech is used as a handle.
public enum SmoothCompositionBuilder {
    public static func fadeDuration(clips: [Clip]) -> Double {
        3 / min(60, max(24, clips.compactMap { $0.video?.nominalFPS }.max() ?? 30))
    }
    public static func build(clips: [Clip], ranges: [[TimeSpan]], canvas: Canvas) async throws -> BuiltComposition {
        let map = TimelineMap(durations: clips.map(\.duration), keepRanges: ranges, crossfadeDuration: fadeDuration(clips: clips))
        let composition = AVMutableComposition()
        guard let first = clips.first?.video, !map.segments.isEmpty else {
            return BuiltComposition(composition: composition, videoComposition: nil, audioMix: nil, map: map, clipIDs: clips.map(\.id))
        }
        let videoTracks = (0..<2).map { _ in composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)! }
        var assets: [AVURLAsset] = []
        defer { withExtendedLifetime(assets) {} }
        var sourceVideo: [AVAssetTrack] = [], sourceAudio: [AVAssetTrack?] = [], audioBounds: [CMTimeRange?] = []
        var audioTracks: [Int: [AVMutableCompositionTrack]] = [:]
        var parameters: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]
        for (i, clip) in clips.enumerated() {
            let asset = AVURLAsset(url: URL(fileURLWithPath: clip.media.path)); assets.append(asset)
            guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw GoatlingError.missingMedia(clip.displayName) }
            sourceVideo.append(video)
            let audio = try await asset.loadTracks(withMediaType: .audio).first
            sourceAudio.append(audio); audioBounds.append(try await audio?.load(.timeRange))
            if audio != nil {
                audioTracks[i] = (0..<2).map { _ in composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)! }
                for track in audioTracks[i]! { let p = AVMutableAudioMixInputParameters(track: track); p.setVolume(0, at: .zero); parameters[track.trackID] = p }
            }
        }
        for (i, s) in map.segments.enumerated() {
            try Task.checkCancellation()
            let range = CMTimeRange(start: time(s.srcStart), end: time(s.srcEnd)), at = time(s.outStart)
            let video = videoTracks[i % 2]
            CompositionBuilder.pad(video, to: at)
            let bounds = try await sourceVideo[s.clipIndex].load(.timeRange)
            let part = CMTimeRangeGetIntersection(range, otherRange: bounds)
            if part.duration > .zero { try video.insertTimeRange(part, of: sourceVideo[s.clipIndex], at: at + part.start - range.start) }
            if let source = sourceAudio[s.clipIndex], let bounds = audioBounds[s.clipIndex], let tracks = audioTracks[s.clipIndex] {
                let track = tracks[i % 2], p = parameters[track.trackID]!
                let content = CMTimeRangeGetIntersection(range, otherRange: bounds)
                if content.duration > .zero {
                    let start = at + content.start - range.start
                    CompositionBuilder.pad(track, to: start)
                    try track.insertTimeRange(content, of: source, at: start)
                }
                let fadeIn = i > 0 ? max(0, map.segments[i - 1].outEnd - s.outStart) : 0
                let fadeOut = i + 1 < map.segments.count ? max(0, s.outEnd - map.segments[i + 1].outStart) : 0
                p.setVolume(1, at: at)
                if fadeIn > 0 { p.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: .init(start: at, duration: time(fadeIn))) }
                if fadeOut > 0 { p.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: .init(start: time(s.outEnd - fadeOut), duration: time(fadeOut))) }
                p.setVolume(0, at: time(s.outEnd))
            }
        }
        let size: CGSize
        switch canvas {
        case .matchFirstClip: size = CGSize(width: first.orientedWidth, height: first.orientedHeight)
        case .fixed(let w, let h): size = CGSize(width: max(2, w / 2 * 2), height: max(2, h / 2 * 2))
        }
        let points = Set(map.segments.flatMap { [$0.outStart, $0.outEnd] }).sorted()
        var instructions: [AVMutableVideoCompositionInstruction] = []
        for (a, b) in zip(points, points.dropFirst()) where b - a > 1e-8 {
            let active = map.segments.indices.filter { map.segments[$0].outStart <= a + 1e-8 && map.segments[$0].outEnd >= b - 1e-8 }
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = .init(start: time(a), end: time(b)); instruction.backgroundColor = CGColor(gray: 0, alpha: 1)
            instruction.layerInstructions = active.reversed().map { i in
                let s = map.segments[i], layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTracks[i % 2])
                layer.setTransform(CompositionBuilder.fit(clips[s.clipIndex].video!, into: size), at: time(a))
                if active.count == 2 && i == active.last {
                    let end = map.segments[i - 1].outEnd, duration = end - s.outStart
                    layer.setOpacityRamp(fromStartOpacity: Float((a - s.outStart) / duration), toEndOpacity: Float((b - s.outStart) / duration), timeRange: instruction.timeRange)
                }
                return layer
            }
            instructions.append(instruction)
        }
        let vc = AVMutableVideoComposition(); vc.renderSize = size
        vc.frameDuration = time(fadeDuration(clips: clips) / 3); vc.instructions = instructions
        vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2; vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2; vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let mix = AVMutableAudioMix(); mix.inputParameters = Array(parameters.values)
        return BuiltComposition(composition: composition.copy() as! AVComposition, videoComposition: vc.copy() as? AVVideoComposition, audioMix: mix.copy() as? AVAudioMix, map: map, clipIDs: clips.map(\.id))
    }
}
