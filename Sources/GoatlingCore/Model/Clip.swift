import Foundation

public struct MediaFingerprint: Codable, Sendable, Equatable {
    public var fileSize: Int64
    public var quickHash: String
    public init(fileSize: Int64, quickHash: String) { self.fileSize = fileSize; self.quickHash = quickHash }
}
public struct MediaRef: Codable, Sendable, Equatable {
    public var path: String
    public var bookmark: Data?
    public var fingerprint: MediaFingerprint
    public init(path: String, bookmark: Data? = nil, fingerprint: MediaFingerprint) {
        self.path = path; self.bookmark = bookmark; self.fingerprint = fingerprint
    }
}
public struct VideoInfo: Codable, Sendable, Equatable {
    public var naturalWidth: Int
    public var naturalHeight: Int
    public var transform: [Double]
    public var orientedWidth: Int
    public var orientedHeight: Int
    public var nominalFPS: Double
    public var isVariableFrameRate: Bool
    public var codec: String
    // Exact source grid, when available. Optional for schema-1 compatibility.
    public var minFrameDurationValue: Int64?
    public var minFrameDurationTimescale: Int32?
    public init(naturalWidth: Int, naturalHeight: Int, transform: [Double] = [1,0,0,1,0,0],
                orientedWidth: Int? = nil, orientedHeight: Int? = nil, nominalFPS: Double = 30,
                isVariableFrameRate: Bool = false, codec: String = "avc1",
                minFrameDurationValue: Int64? = nil, minFrameDurationTimescale: Int32? = nil) {
        self.naturalWidth = naturalWidth; self.naturalHeight = naturalHeight; self.transform = transform
        self.orientedWidth = orientedWidth ?? naturalWidth; self.orientedHeight = orientedHeight ?? naturalHeight
        self.nominalFPS = nominalFPS; self.isVariableFrameRate = isVariableFrameRate; self.codec = codec
        self.minFrameDurationValue = minFrameDurationValue; self.minFrameDurationTimescale = minFrameDurationTimescale
    }
}
public struct AudioInfo: Codable, Sendable, Equatable {
    public var sampleRate: Double
    public var channels: Int
    public var codec: String
    public init(sampleRate: Double = 48000, channels: Int = 2, codec: String = "aac ") {
        self.sampleRate = sampleRate; self.channels = channels; self.codec = codec
    }
}
public struct TranscriptionParams: Codable, Sendable, Equatable {
    public var model: String
    public var language: String?
    public var promptVersion: Int
    public var detectedLanguage: String?
    public init(model: String = "whisper-1", language: String? = "en", promptVersion: Int = 1, detectedLanguage: String? = nil) {
        self.model = model; self.language = language; self.promptVersion = promptVersion; self.detectedLanguage = detectedLanguage
    }
}
public struct Clip: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var displayName: String
    public var media: MediaRef
    public var video: VideoInfo?
    public var audio: AudioInfo?
    public var duration: Double
    public var transcription: TranscriptionParams?
    public init(id: UUID = UUID(), displayName: String, media: MediaRef, video: VideoInfo?, audio: AudioInfo?, duration: Double, transcription: TranscriptionParams? = nil) {
        self.id = id; self.displayName = displayName; self.media = media; self.video = video
        self.audio = audio; self.duration = duration; self.transcription = transcription
    }
}
