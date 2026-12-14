import Foundation
import AVFoundation
import Observation
import GoatlingCore

@MainActor @Observable
final class PlayerController {
    let player = AVPlayer()
    private(set) var built: BuiltComposition?
    private(set) var currentTime = 0.0
    private(set) var isPlaying = false
    private(set) var error: String?
    var mode: PlaybackMode = .original
    var playbackRate: Float = 1
    private var observer: Any?
    private var auditionTask: Task<Void, Never>?
    private var rebuildTask: Task<Void, Never>?
    private var generation = 0
    init() {
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                self.isPlaying = self.player.rate != 0
            }
        }
    }
    func rebuild(_ manifest: ProjectManifest, ranges: [[TimeSpan]]? = nil) {
        auditionTask?.cancel(); auditionTask = nil
        rebuildTask?.cancel(); generation += 1
        let version = generation, selectedMode = mode
        rebuildTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                let result = try await CompositionBuilder().build(clips: manifest.clips, keepRanges: ranges, canvas: manifest.settings.canvas, mode: selectedMode, smooth: manifest.settings.cleanup.smoothJumpCuts)
                try Task.checkCancellation()
                guard let self, version == self.generation else { return }
                let oldSource = self.built?.map.source(forOutput: self.currentTime)
                let oldID = oldSource.flatMap { source in self.built?.clipIDs.indices.contains(source.clip) == true ? self.built?.clipIDs[source.clip] : nil }
                let rate = self.player.rate
                self.player.pause()
                self.built = result
                if result.map.outputDuration == 0 { self.player.replaceCurrentItem(with: nil); self.currentTime = 0; self.isPlaying = false; self.error = nil; return }
                let item = AVPlayerItem(asset: result.composition)
                item.videoComposition = result.videoComposition; item.audioMix = result.audioMix
                self.player.replaceCurrentItem(with: item)
                let target = oldID.flatMap { result.clipIDs.firstIndex(of: $0) }.map {
                    result.map.outputSnapped(forSource: oldSource?.t ?? 0, clip: $0)
                } ?? 0
                await self.player.seek(to: CMTime(seconds: target, preferredTimescale: 600_000), toleranceBefore: .zero, toleranceAfter: .zero)
                guard version == self.generation else { return }
                self.currentTime = target; self.player.rate = rate; self.error = nil
            } catch is CancellationError {} catch { self?.error = error.localizedDescription }
        }
    }
    func suspendRebuild() { rebuildTask?.cancel(); generation += 1 }
    func seek(_ value: Double) {
        let target = max(0, min(value, built?.map.outputDuration ?? 0))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600_000), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
    }
    func audition(_ project: ProjectManifest, clip: UUID, span: TimeSpan, ranges: [[TimeSpan]]) {
        auditionTask?.cancel(); rebuildTask?.cancel(); generation += 1
        let ticket = generation, previousMode = mode
        auditionTask = Task { [weak self] in
            do {
                let original = try await CompositionBuilder().build(clips: project.clips, canvas: project.settings.canvas, mode: .original)
                try Task.checkCancellation()
                guard let self, self.generation == ticket, let index = original.clipIDs.firstIndex(of: clip) else { return }
                let start = original.map.joined(forSource: max(0, span.start - 1), clip: index)
                let end = original.map.joined(forSource: min(project.clips[index].duration, span.end + 1), clip: index)
                let item = AVPlayerItem(asset: original.composition); item.videoComposition = original.videoComposition; item.audioMix = original.audioMix
                self.player.pause(); self.mode = .original; self.built = original; self.player.replaceCurrentItem(with: item)
                await self.player.seek(to: CMTime(seconds: start, preferredTimescale: 600_000), toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation(); self.player.rate = 1
                try await Task.sleep(for: .seconds(max(0.1, end - start)))
                guard self.generation == ticket else { return }
                self.player.pause(); self.mode = previousMode; self.rebuild(project, ranges: ranges)
            } catch is CancellationError {} catch { self?.error = error.localizedDescription }
        }
    }
    func playSelection(_ project: ProjectManifest, joined: TimeSpan, ranges: [[TimeSpan]]) {
        auditionTask?.cancel(); rebuildTask?.cancel(); generation += 1
        let ticket = generation, previousMode = mode
        auditionTask = Task { [weak self] in
            do {
                let original = try await CompositionBuilder().build(clips: project.clips, canvas: project.settings.canvas)
                guard let self, ticket == generation else { return }
                let item = AVPlayerItem(asset: original.composition); item.videoComposition = original.videoComposition; item.audioMix = original.audioMix
                player.pause(); mode = .original; built = original; player.replaceCurrentItem(with: item)
                await player.seek(to: CMTime(seconds: joined.start, preferredTimescale: 600_000), toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation(); player.rate = playbackRate
                try await Task.sleep(for: .seconds(joined.duration / Double(playbackRate)))
                guard ticket == generation else { return }
                player.pause(); mode = previousMode; rebuild(project, ranges: ranges)
            } catch is CancellationError {} catch { self?.error = error.localizedDescription }
        }
    }
    func jumpCut(_ direction: Int) {
        let points = built?.map.segments.dropFirst().map(\.outStart) ?? []
        seek(direction > 0 ? (points.first { $0 > currentTime + 0.05 } ?? built?.map.outputDuration ?? 0) : (points.last { $0 < currentTime - 0.05 } ?? 0))
    }
    func togglePlay() { if player.rate == 0 { player.rate = playbackRate; isPlaying = true } else { player.pause(); isPlaying = false } }
    func stop() {
        auditionTask?.cancel(); rebuildTask?.cancel(); player.pause(); player.replaceCurrentItem(with: nil)
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
    }
}
