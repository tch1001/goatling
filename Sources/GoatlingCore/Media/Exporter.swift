import Foundation
import AVFoundation

public struct ExportReceipt: Codable, Sendable, Equatable {
    public let destination: URL
    public let expectedDuration: Double
    public let actualDuration: Double
    public let bytes: Int64
    public init(destination: URL, expectedDuration: Double, actualDuration: Double, bytes: Int64) {
        self.destination = destination; self.expectedDuration = expectedDuration; self.actualDuration = actualDuration; self.bytes = bytes
    }
}
public struct Exporter: Sendable {
    public init() {}
    public func prepare(project: ProjectManifest, audio: [UUID: AnalyzedAudio], transcripts: [UUID: ClipTranscript] = [:]) async throws -> BuiltComposition {
        try Task.checkCancellation()
        let ranges = CutPlanner.plan(project, audio: audio, transcripts: transcripts)
        return try await CompositionBuilder().build(clips: project.clips, keepRanges: ranges, canvas: project.settings.canvas, mode: .cut, smooth: project.settings.cleanup.smoothJumpCuts)
    }
    public static func presetName(_ preset: Preset) -> String {
        switch preset {
        case .h264Source: AVAssetExportPresetHighestQuality
        case .hevcSource: AVAssetExportPresetHEVCHighestQuality
        case .h2641080: AVAssetExportPreset1920x1080
        case .h264720: AVAssetExportPreset1280x720
        }
    }
    public static func fileType(_ container: Container) -> AVFileType { container == .mp4 ? .mp4 : .mov }
    public func compatiblePresets(for built: BuiltComposition, container: Container) async throws -> [Preset] {
        var result: [Preset] = []
        for preset in Preset.allCases {
            try Task.checkCancellation()
            if await AVAssetExportSession.compatibility(ofExportPreset: Self.presetName(preset), with: built.composition, outputFileType: Self.fileType(container)) {
                result.append(preset)
            }
        }
        return result
    }
    public func export(_ built: BuiltComposition, clips: [Clip], settings: ExportSettings,
                       to destination: URL, overwrite: Bool = false,
                       stallTimeout: Double = 60, omitAudioMix: Bool = false, subtitles: String? = nil, progress: @escaping ProgressSink = { _, _ in }) async throws -> ExportReceipt {
        try Task.checkCancellation()
        try ExportPreflight.validate(destination: destination, clips: clips, map: built.map)
        guard !settings.writeSRT || subtitles != nil else { throw GoatlingError.invalid("Prepare subtitles before exporting.") }
        let preset = Self.presetName(settings.preset), fileType = Self.fileType(settings.container)
        guard await AVAssetExportSession.compatibility(ofExportPreset: preset, with: built.composition, outputFileType: fileType) else {
            throw GoatlingError.invalid("This export preset is not compatible with the selected format and media.")
        }
        try Task.checkCancellation()
        guard let session = AVAssetExportSession(asset: built.composition, presetName: preset) else {
            throw GoatlingError.invalid("Cannot create the native export session.")
        }
        session.videoComposition = built.videoComposition
        session.audioMix = omitAudioMix ? nil : built.audioMix
        session.timeRange = CMTimeRange(start: .zero, duration: time(built.map.outputDuration))
        session.shouldOptimizeForNetworkUse = settings.container == .mp4 // MP4 header placement; no network access.
        let watchdog = ExportWatchdog(seconds: max(0.1, stallTimeout))
        nonisolated(unsafe) let sessionForCancellationOnly = session
        let watchdogTask = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(min(1, max(0.05, stallTimeout / 4)))) } catch { return }
                if await watchdog.check() { sessionForCancellationOnly.cancelExport(); return }
            }
        }
        defer { watchdogTask.cancel() }
        let states = session.states(updateInterval: 0.25)
        let progressTask = Task {
            for await state in states {
                if Task.isCancelled { break }
                switch state {
                case .pending: progress(0, "Preparing export")
                case .waiting: progress(0, "Waiting for encoder")
                case .exporting(let value):
                    let fraction = min(1, max(0, value.fractionCompleted))
                    await watchdog.observe(fraction)
                    progress(fraction, "Exporting")
                @unknown default: break
                }
                // Some SDK versions yield identical states in a tight loop at completion.
                do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
            }
        }
        // Apple's own async export API uses this same cancellation-only reference.
        // All configuration and export access stay in this function; cancelExport is thread-safe.
        defer { progressTask.cancel() }
        do {
            let actualDuration = try await ExportFiles.write(to: destination, overwrite: overwrite) { partial in
                try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    try await session.export(to: partial, as: fileType)
                    if await watchdog.expired { throw GoatlingError.invalid("Export encoder stalled.") }
                    try Task.checkCancellation()
                } onCancel: {
                    sessionForCancellationOnly.cancelExport()
                }
                let duration = try await AVURLAsset(url: partial).load(.duration).seconds
                guard duration.isFinite, abs(duration - built.map.outputDuration) <= 0.1 else {
                    throw GoatlingError.invalid(String(format: "Export duration mismatch: expected %.6f s, received %.6f s.", built.map.outputDuration, duration))
                }
                return duration
            }
            progressTask.cancel(); watchdogTask.cancel()
            if settings.writeSRT, let subtitles {
                do { try SRTWriter.write(subtitles, to: destination.deletingPathExtension().appendingPathExtension("srt")) }
                catch { throw GoatlingError.invalid("Video exported successfully, but subtitles could not be saved: \(error.localizedDescription)") }
            }
            progress(1, "Export complete")
            let bytes = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            await Log.shared.info("Export completed: \(settings.container.rawValue), \(settings.preset.rawValue), \(bytes) bytes")
            return .init(destination: destination, expectedDuration: built.map.outputDuration, actualDuration: actualDuration, bytes: bytes)
        } catch {
            progressTask.cancel()
            if await watchdog.expired {
                throw GoatlingError.invalid("Export stalled: no progress for \(String(format: "%.2g", max(0.1, stallTimeout))) seconds. The encoder was cancelled and partial files removed. Try H.264 source size.")
            }
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            await Log.shared.info("Export failed: \(Self.describe(error))")
            throw error
        }
    }
    public static func describe(_ error: any Error) -> String {
        let value = error as NSError
        let underlying = (value.userInfo[NSUnderlyingErrorKey] as? NSError).map { " Underlying: \($0.domain) \($0.code)." } ?? ""
        return "\(value.localizedDescription) [\(value.domain) \(value.code)].\(underlying)"
    }
}
