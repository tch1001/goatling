import Foundation
import AVFoundation
import Testing
@testable import GoatlingCore

@Test(.enabled(if: mediaFixturesPresent(["720p30.mp4", "no-audio.mp4", "hevc.mp4"]), "Optional external media fixtures are absent; set GOATLING_MEDIA.")) func compositionAudioSegmentsPreserveMissingClipSpan() async throws {
    // Metadata/edit-list test: no decoder or encoder is needed. Optional external media
    // fixtures keep binary media out of the repository.
    let root = ProcessInfo.processInfo.environment["GOATLING_MEDIA"] ?? "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media"
    let paths = ["720p30.mp4", "no-audio.mp4", "hevc.mp4"].map { URL(fileURLWithPath: root).appendingPathComponent($0) }
    var clips: [Clip] = []
    for path in paths { clips.append(try await MediaProbe().probe(path)) }
    for mode in [PlaybackMode.original, .cut] {
        let ranges = clips.map { [TimeSpan(1, $0.duration - 1)] }
        let result = try await CompositionBuilder().build(clips: clips, keepRanges: ranges, mode: mode)
        let tracks = try await result.composition.loadTracks(withMediaType: .audio)
        #expect(tracks.count == 2)
        let length = mode == .original ? clips[0].duration : clips[0].duration - 2
        for (i, track) in tracks.enumerated() {
            let segments = try await track.load(.segments)
            let audible = segments.filter { !$0.isEmpty }
            #expect(audible.count == 1)
            let segment = try #require(audible.first)
            #expect(abs(segment.timeMapping.target.start.seconds - Double(i * 2) * length) < 0.001)
            #expect(abs(segment.timeMapping.target.duration.seconds - length) < 0.001)
            #expect(abs(segment.timeMapping.source.start.seconds - (mode == .original ? 0 : 1)) < 0.001)
            #expect(audible.allSatisfy { $0.timeMapping.target.end.seconds <= length + 0.001 || $0.timeMapping.target.start.seconds >= 2 * length - 0.001 })
        }
        #expect(result.audioMix?.inputParameters.count == 2)

    }
}

@Test(.enabled(if: mediaFixturesPresent(["no-audio.mp4", "hevc.mp4"]), "Optional external media fixtures are absent; set GOATLING_MEDIA.")) func leadingAndTrailingMissingAudioKeepTheirDuration() async throws {
    let root = ProcessInfo.processInfo.environment["GOATLING_MEDIA"] ?? "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media"
    let silent = try await MediaProbe().probe(URL(fileURLWithPath: root).appendingPathComponent("no-audio.mp4"))
    let audible = try await MediaProbe().probe(URL(fileURLWithPath: root).appendingPathComponent("hevc.mp4"))
    let built = try await CompositionBuilder().build(clips: [silent, audible, silent])
    let audio = try #require(try await built.composition.loadTracks(withMediaType: .audio).first)
    let segments = try await audio.load(.segments)
    let content = try #require(segments.first { !$0.isEmpty })
    #expect(abs(content.timeMapping.target.start.seconds - silent.duration) < 0.001)
    // AVFoundation trims trailing empty edits from the copied audio track. Video
    // still carries the full span; there must be no audible segment in that tail.
    #expect(segments.filter { !$0.isEmpty }.allSatisfy { $0.timeMapping.target.end.seconds <= 16.001 })
    #expect(abs(built.composition.duration.seconds - 24) < 0.001)
}

@Test(.enabled(if: mediaFixturesPresent(["720p30.mp4"]), "Optional external media fixtures are absent; set GOATLING_MEDIA.")) func smoothPreviewAndExportContainRealDissolvesAndAudioCrossfades() async throws {
    let root = ProcessInfo.processInfo.environment["GOATLING_MEDIA"] ?? "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media"
    let clip = try await MediaProbe().probe(URL(fileURLWithPath: root).appendingPathComponent("720p30.mp4"))
    let built = try await CompositionBuilder().build(clips: [clip], keepRanges: [[.init(0, 2), .init(4, 6)]], mode: .cut, smooth: true)
    #expect(abs(built.map.outputDuration - 3.9) < 0.001)
    #expect(abs(built.composition.duration.seconds - built.map.outputDuration) < 0.001)
    let instruction = try #require(built.videoComposition?.instructions.first { $0.timeRange.start.seconds > 1.89 && $0.timeRange.start.seconds < 1.91 } as? AVVideoCompositionInstruction)
    #expect(instruction.layerInstructions.count == 2)
    var a: Float = -1, b: Float = -1, range = CMTimeRange.zero
    #expect(instruction.layerInstructions[0].getOpacityRamp(for: CMTime(seconds: 1.95, preferredTimescale: 600), startOpacity: &a, endOpacity: &b, timeRange: &range))
    #expect(a == 0 && b == 1)
    let mixes = try #require(built.audioMix?.inputParameters)
    #expect(mixes.count == 2)
    var fades: Set<String> = []
    for mix in mixes {
        if mix.getVolumeRamp(for: CMTime(seconds: 1.95, preferredTimescale: 600), startVolume: &a, endVolume: &b, timeRange: &range) { fades.insert("\(Int(a))-\(Int(b))") }
    }
    #expect(fades == ["0-1", "1-0"])
}

@Test(.enabled(if: mediaFixturesPresent(["720p30.mp4", "portrait.mov", "no-audio.mp4", "hevc.mp4", "/Users/fish/Tribe-Video-Cleaner/uploads/input-f2e84192-0883-4f07-8330-09a29348a2c4.mov"]), "Optional external media fixtures are absent; set GOATLING_MEDIA.")) func fiveClipJoinMutesEveryTrackThroughoutNoAudioSpan() async throws {
    let root = ProcessInfo.processInfo.environment["GOATLING_MEDIA"] ?? "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media"
    let source = "/Users/fish/Tribe-Video-Cleaner/uploads/input-f2e84192-0883-4f07-8330-09a29348a2c4.mov"
    let urls = [URL(fileURLWithPath: source)] + ["720p30.mp4", "portrait.mov", "no-audio.mp4", "hevc.mp4"].map { URL(fileURLWithPath: root).appendingPathComponent($0) }
    var clips: [Clip] = []
    for url in urls { clips.append(try await MediaProbe().probe(url)) }
    let built = try await CompositionBuilder().build(clips: clips)
    let tracks = try await built.composition.loadTracks(withMediaType: .audio)
    #expect(tracks.count == 4)
    let silentStart = clips.prefix(3).reduce(0) { $0 + $1.duration }, silentEnd = silentStart + clips[3].duration
    for (index, track) in tracks.enumerated() {
        let clipIndex = index == 3 ? 4 : index
        let expected = clips.prefix(clipIndex).reduce(0) { $0 + $1.duration }
        let segments = try await track.load(.segments)
        let content = try #require(segments.first { !$0.isEmpty })
        #expect(abs(content.timeMapping.target.start.seconds - expected) < 0.002)
        #expect(segments.filter { !$0.isEmpty }.allSatisfy { $0.timeMapping.target.end.seconds <= silentStart + 0.001 || $0.timeMapping.target.start.seconds >= silentEnd - 0.001 })
    }
    for mix in built.audioMix!.inputParameters {
        var a: Float = -1, b: Float = -1, range = CMTimeRange.zero
        #expect(mix.getVolumeRamp(for: CMTime(seconds: silentStart + 1, preferredTimescale: 600_000), startVolume: &a, endVolume: &b, timeRange: &range))
        #expect(a == 0 && b == 0)
    }
}
