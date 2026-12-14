import Foundation

public enum Container: String, Codable, Sendable, CaseIterable { case mp4, mov }
public enum Preset: String, Codable, Sendable, CaseIterable {
    case h264Source, hevcSource, h2641080, h264720
    public static var availableInUI: [Preset] { allCases.filter { $0 != .hevcSource } }
    public var title: String { switch self {
        case .h264Source: "H.264 · source size"; case .hevcSource: "HEVC · source size"
        case .h2641080: "H.264 · 1080p"; case .h264720: "H.264 · 720p"
    } }
}
public enum LanguageChoice: Codable, Sendable, Equatable { case useGlobal, auto, code(String) }
public enum Canvas: Codable, Sendable, Equatable { case matchFirstClip, fixed(width: Int, height: Int) }

public struct CleanupSettings: Codable, Sendable, Equatable {
    public var cutSilences: Bool = true
    public var minSilence: Double = 0.60
    public var pauseTarget: Double? = nil
    public var smoothJumpCuts = false
    public var cutAI = true
    public var padAfterSpeech: Double = 0.15
    public var padBeforeSpeech: Double = 0.10
    public var silenceThresholdDB: Double? = nil
    public var cutFillers: Bool = true
    public var alwaysFillers: [String] = ["um","uh","uhm","umm","erm","er","ah","hmm","mm","mhm","eh"]
    public var contextualFillers: [String] = ["like","you know","i mean","sort of","kind of","basically","actually","literally","right","so","well","okay so"]
    public var neverFillers: [String] = []
    public var cutRetakes: Bool = true
    public var retakeSimilarity: Double = 0.75
    public init() {}
    enum CodingKeys: CodingKey { case pauseTarget, smoothJumpCuts, cutAI, cutSilences, minSilence, padAfterSpeech, padBeforeSpeech, silenceThresholdDB, cutFillers, alwaysFillers, contextualFillers, neverFillers, cutRetakes, retakeSimilarity }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cutSilences = try c.decodeIfPresent(Bool.self, forKey: .cutSilences) ?? true
        pauseTarget = try c.decodeIfPresent(Double.self, forKey: .pauseTarget)
        smoothJumpCuts = try c.decodeIfPresent(Bool.self, forKey: .smoothJumpCuts) ?? false
        cutAI = try c.decodeIfPresent(Bool.self, forKey: .cutAI) ?? true
        minSilence = try c.decodeIfPresent(Double.self, forKey: .minSilence) ?? 0.60
        padAfterSpeech = try c.decodeIfPresent(Double.self, forKey: .padAfterSpeech) ?? 0.15
        padBeforeSpeech = try c.decodeIfPresent(Double.self, forKey: .padBeforeSpeech) ?? 0.10
        silenceThresholdDB = try c.decodeIfPresent(Double.self, forKey: .silenceThresholdDB)
        cutFillers = try c.decodeIfPresent(Bool.self, forKey: .cutFillers) ?? true
        alwaysFillers = try c.decodeIfPresent([String].self, forKey: .alwaysFillers) ?? ["um","uh","uhm","umm","erm","er","ah","hmm","mm","mhm","eh"]
        contextualFillers = try c.decodeIfPresent([String].self, forKey: .contextualFillers) ?? ["like","you know","i mean","sort of","kind of","basically","actually","literally","right","so","well","okay so"]
        neverFillers = try c.decodeIfPresent([String].self, forKey: .neverFillers) ?? []
        cutRetakes = try c.decodeIfPresent(Bool.self, forKey: .cutRetakes) ?? true
        retakeSimilarity = try c.decodeIfPresent(Double.self, forKey: .retakeSimilarity) ?? 0.75
    }
}

public struct ExportSettings: Codable, Sendable, Equatable {
    public var container: Container = .mp4
    public var preset: Preset = .h264Source
    public var writeSRT: Bool = false
    public init() {}
    enum CodingKeys: CodingKey { case container, preset, writeSRT }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        container = try c.decodeIfPresent(Container.self, forKey: .container) ?? .mp4
        preset = try c.decodeIfPresent(Preset.self, forKey: .preset) ?? .h264Source
        writeSRT = try c.decodeIfPresent(Bool.self, forKey: .writeSRT) ?? false
    }
}

public struct ProjectSettings: Codable, Sendable, Equatable {
    public var cleanup: CleanupSettings = CleanupSettings()
    public var export: ExportSettings = ExportSettings()
    public var language: LanguageChoice = .useGlobal
    public var canvas: Canvas = .matchFirstClip
    public init() {}
    enum CodingKeys: CodingKey { case cleanup, export, language, canvas }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cleanup = try c.decodeIfPresent(CleanupSettings.self, forKey: .cleanup) ?? CleanupSettings()
        export = try c.decodeIfPresent(ExportSettings.self, forKey: .export) ?? ExportSettings()
        language = try c.decodeIfPresent(LanguageChoice.self, forKey: .language) ?? .useGlobal
        canvas = try c.decodeIfPresent(Canvas.self, forKey: .canvas) ?? .matchFirstClip
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public var transcriptionLanguage: String? = "en"
    public var whisperModel: String = "whisper-1"
    public var anthropicModel: String = "claude-haiku-5-5"
    public var llmEnabledByDefault: Bool = true
    public var defaultCleanup: CleanupSettings = CleanupSettings()
    public var defaultExport: ExportSettings = ExportSettings()
    public var lastProjectID: UUID? = nil
    public init() {}
    enum CodingKeys: CodingKey { case transcriptionLanguage, whisperModel, anthropicModel, llmEnabledByDefault, defaultCleanup, defaultExport, lastProjectID }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(transcriptionLanguage, forKey: .transcriptionLanguage)
        try c.encode(whisperModel, forKey: .whisperModel)
        try c.encode(anthropicModel, forKey: .anthropicModel)
        try c.encode(llmEnabledByDefault, forKey: .llmEnabledByDefault)
        try c.encode(defaultCleanup, forKey: .defaultCleanup)
        try c.encode(defaultExport, forKey: .defaultExport)
        try c.encodeIfPresent(lastProjectID, forKey: .lastProjectID)
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transcriptionLanguage = c.contains(.transcriptionLanguage) ? (try c.decodeIfPresent(String.self, forKey: .transcriptionLanguage)) : "en"
        whisperModel = try c.decodeIfPresent(String.self, forKey: .whisperModel) ?? "whisper-1"
        anthropicModel = try c.decodeIfPresent(String.self, forKey: .anthropicModel) ?? "claude-haiku-5-5"
        llmEnabledByDefault = try c.decodeIfPresent(Bool.self, forKey: .llmEnabledByDefault) ?? true
        defaultCleanup = try c.decodeIfPresent(CleanupSettings.self, forKey: .defaultCleanup) ?? CleanupSettings()
        defaultExport = try c.decodeIfPresent(ExportSettings.self, forKey: .defaultExport) ?? ExportSettings()
        lastProjectID = try c.decodeIfPresent(UUID.self, forKey: .lastProjectID)
    }
}
