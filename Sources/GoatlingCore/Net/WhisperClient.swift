import Foundation

public struct WhisperResponse: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable { public var word: String; public var start: Double; public var end: Double }
    public struct Part: Codable, Sendable, Equatable {
        public var start: Double; public var end: Double; public var text: String
        public var avg_logprob: Double?; public var no_speech_prob: Double?
    }
    public var language: String?
    public var duration: Double?
    public var words: [Entry]?
    public var segments: [Part]?
}
public struct WhisperClient: Sendable {
    public static let promptVersion = 1
    public static let prompt = "Umm, let me think like, hmm... Okay, here's what I'm, like, thinking."
    public let http: HTTPClient
    public init(http: HTTPClient = HTTPClient()) { self.http = http }
    public static func fields(language: String?) -> [(String, String)] {
        var fields = [("model", "whisper-1"), ("response_format", "verbose_json"), ("timestamp_granularities[]", "word"), ("timestamp_granularities[]", "segment"), ("prompt", prompt)]
        if let language { fields.append(("language", language)) }
        return fields
    }
    public func transcribe(file: URL, language: String?, key: String, progress: @escaping ProgressSink = { _, _ in }) async throws -> WhisperResponse {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw GoatlingError.invalid("Add an OpenAI key in Settings.") }
        guard (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 24_000_000 else { throw HTTPFailure(kind: .tooLarge, status: 413, type: nil, message: "Audio chunk exceeds 24 MB.") }
        let multipart = try MultipartFile(fields: Self.fields(language: language), file: file); defer { multipart.remove() }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"; request.timeoutInterval = 300
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(multipart.boundary)", forHTTPHeaderField: "Content-Type")
        await http.log?.info("Whisper fields: model=whisper-1, response_format=verbose_json, timestamp_granularities[]=word,segment, language=\(language ?? "Auto (omitted)"), promptVersion=1")
        let data = try await http.send(request, upload: multipart.url, progress: progress)
        return try JSONDecoder().decode(WhisperResponse.self, from: data)
    }
}
