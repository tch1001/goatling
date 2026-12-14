import Foundation
import AVFoundation
import Speech

public struct SpeechTimingService: Sendable {
    public init() {}
    public func refine(clip: Clip, transcript: ClipTranscript, audio: AnalyzedAudio, project: UUID, store: ProjectStore,
                       allowInstall: Bool = false, requestAuthorization: Bool = false, force: Bool = false,
                       progress: @escaping ProgressSink = { _, _ in }) async throws -> TimingAlignment {
        if !force, let cached = try await store.loadTiming(project: project, transcript: transcript, audio: audio), cached.engine == "apple-speech" { return cached }
        let result: TimingAlignment
        do {
            guard #available(macOS 26, *) else { throw GoatlingError.invalid("On-device timing needs macOS 26. Energy refinement remains available.") }
            let recognized = try await recognize(clip: clip, language: transcript.params.language ?? transcript.params.detectedLanguage ?? "en", allowInstall: allowInstall, requestAuthorization: requestAuthorization, progress: progress)
            result = await Task.detached { TimingRefiner.refine(transcript: transcript, recognized: recognized, audio: audio, duration: clip.duration) }.value
        } catch is CancellationError { throw CancellationError() }
        catch {
            result = await Task.detached { TimingRefiner.refine(transcript: transcript, recognized: [], audio: audio, duration: clip.duration, notice: "Speech timing unavailable: \(error.localizedDescription) Using energy-constrained Whisper timing; inspect uncertain words in the waveform.") }.value
        }
        try Task.checkCancellation()
        try await store.writeArtifact(JSONCoding.encoder().encode(result), project: project, relativePath: "audio/\(clip.id)/timing.json")
        return result
    }
    @available(macOS 26, *)
    private func recognize(clip: Clip, language: String, allowInstall: Bool, requestAuthorization: Bool, progress: @escaping ProgressSink) async throws -> [Word] {
        guard SpeechTranscriber.isAvailable else { throw GoatlingError.invalid("SpeechTranscriber is unavailable on this Mac.") }
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined && requestAuthorization {
            status = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) } }
        }
        guard status == .authorized else { throw GoatlingError.invalid("Allow Speech Recognition in System Settings, then Refine timing. No audio is uploaded.") }
        // Whisper's detected language is often an English name, while an explicit
        // language is an ISO code. Resolve both without sending anything remotely.
        let names = Locale(identifier: "en"), supported = await SpeechTranscriber.supportedLocales
        let requested = supported.first { locale in
            guard let code = locale.language.languageCode?.identifier else { return false }
            return names.localizedString(forLanguageCode: code)?.lowercased() == language.lowercased()
        } ?? Locale(identifier: language)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else { throw GoatlingError.invalid("No on-device Speech model supports \(language).") }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if await AssetInventory.status(forModules: [transcriber]) != .installed {
            guard allowInstall else { throw GoatlingError.invalid("Speech model is not installed. Choose Install Speech model & refine to download Apple's model.") }
            progress(0, "Installing on-device Speech model")
            _ = try await AssetInventory.reserve(locale: locale)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
        }
        try Task.checkCancellation()
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Goatling-Speech-\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        progress(0.02, "Preparing local speech audio")
        guard let inputFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw GoatlingError.invalid("Speech has no compatible audio format.") }
        try await writePCM(clip: clip, to: temporary, sampleRate: inputFormat.sampleRate, channels: inputFormat.channelCount)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let results = Task<[Word], any Error> {
            var words: [Word] = []
            for try await result in transcriber.results {
                try Task.checkCancellation()
                guard result.isFinal else { continue }
                for run in result.text.runs {
                    guard let range = run.audioTimeRange, range.duration.seconds > 0 else { continue }
                    let texts = String(result.text[run.range].characters).split(whereSeparator: \.isWhitespace).map(String.init)
                    for (i, text) in texts.enumerated() {
                        let step = range.duration.seconds / Double(max(1, texts.count))
                        words.append(.init(text: text, start: range.start.seconds + Double(i) * step, end: range.start.seconds + Double(i + 1) * step))
                    }
                }
                progress(min(0.99, result.range.end.seconds / max(0.1, clip.duration)), "Aligning words on this Mac")
            }
            return words
        }
        do {
            return try await withTaskCancellationHandler {
                let file = try AVAudioFile(forReading: temporary, commonFormat: inputFormat.commonFormat, interleaved: inputFormat.isInterleaved)
                _ = try await analyzer.analyzeSequence(from: file)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                let words = try await results.value
                guard !words.isEmpty else { throw GoatlingError.invalid("Speech returned no timed words.") }
                progress(1, "On-device timing complete")
                return words
            } onCancel: { results.cancel(); Task { await analyzer.cancelAndFinishNow() } }
        } catch { results.cancel(); await analyzer.cancelAndFinishNow(); throw error }
    }
    private func writePCM(clip: Clip, to url: URL, sampleRate: Double, channels: AVAudioChannelCount) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: clip.media.path))
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw GoatlingError.invalid("No audio to align.") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        guard reader.canAdd(output) else { throw GoatlingError.invalid("Cannot prepare local Speech audio.") }; reader.add(output)
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: channels, interleaved: true)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        guard reader.startReading() else { throw reader.error ?? GoatlingError.invalid("Cannot decode local Speech audio.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var written: Int64 = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let target = max(0, Int64((timestamp * sampleRate).rounded()))
            while written < target {
                let count = AVAudioFrameCount(min(Int64(sampleRate), target - written)), silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate))!
                silence.frameLength = count; memset(silence.int16ChannelData![0], 0, Int(count) * Int(channels) * 2); try file.write(from: silence); written += Int64(count)
            }
            let bytes = CMBlockBufferGetDataLength(block), count = AVAudioFrameCount(bytes / (2 * Int(channels)))
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
            buffer.frameLength = count
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: buffer.int16ChannelData![0]) == kCMBlockBufferNoErr else { throw GoatlingError.invalid("Unreadable local PCM") }
            try file.write(from: buffer); written += Int64(count)
        }
        guard reader.status == .completed else { throw reader.error ?? GoatlingError.invalid("Local Speech audio decode failed.") }
    }
}
public extension ProjectStore {
    func loadTiming(project: UUID, transcript: ClipTranscript, audio: AnalyzedAudio) throws -> TimingAlignment? {
        guard let data = try? readArtifact(project: project, relativePath: "audio/\(transcript.clipID)/timing.json"),
              let result = try? JSONCoding.decoder().decode(TimingAlignment.self, from: data), result.schemaVersion == 1,
              result.key == TimingRefiner.key(transcript: transcript, audio: audio), result.timings.count == transcript.words.count,
              result.timings.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }) else { return nil }
        return result
    }
}
