import Foundation

public struct AnthropicResponse: Codable, Sendable {
    public struct Block: Codable, Sendable { public var type: String; public var text: String? }
    public var content: [Block]?
    public var stop_reason: String?
    public var text: String? { content?.first { $0.type == "text" }?.text }
}
public actor AnthropicFormatSupport {
    private var unsupported: Set<String> = []
    public init() {}
    public func supports(_ model: String) -> Bool { !unsupported.contains(model) }
    public func disable(_ model: String) { unsupported.insert(model) }
}
public struct AnthropicClient: Sendable {
    public let http: HTTPClient
    public let formatSupport: AnthropicFormatSupport
    public init(http: HTTPClient = HTTPClient(), formatSupport: AnthropicFormatSupport = AnthropicFormatSupport()) { self.http = http; self.formatSupport = formatSupport }
    /// The only place that knows the provider's structured-output wire format.
    public static func request(model: String = "claude-haiku-5-5", key: String, text: String, structured: Bool = true) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"; request.timeoutInterval = 300
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let item: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["start", "end", "kind", "confidence", "reason"], "properties": [
            "start": ["type": "integer"], "end": ["type": "integer"], "kind": ["type": "string", "enum": ["filler", "false_start", "retake", "tangent"]], "confidence": ["type": "string", "enum": ["high", "low"]], "reason": ["type": "string"]]]
        let schema: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["cuts"], "properties": ["cuts": ["type": "array", "items": item]]]
        var config: [String: Any] = ["effort": "medium"]
        if structured { config["format"] = ["type": "json_schema", "schema": schema] }
        var body: [String: Any] = ["model": model, "max_tokens": 16000, "system": LLMAnalyzer.systemPrompt, "messages": [["role": "user", "content": text]], "output_config": config]
        if ["claude-opus-5-5", "claude-sonnet-5-5"].contains(model) {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta"); body["fallbacks"] = "default"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }
    public func analyze(model: String, key: String, text: String, allowFormatFallback: Bool, progress: @escaping ProgressSink = { _, _ in }) async throws -> AnthropicResponse {
        guard !key.isEmpty else { throw GoatlingError.invalid("Add an Anthropic key in Settings.") }
        let structured = await formatSupport.supports(model)
        do {
            return try JSONDecoder().decode(AnthropicResponse.self, from: await http.send(Self.request(model: model, key: key, text: text, structured: structured), progress: progress))
        } catch let error as HTTPFailure where error.kind == .modelUnavailable {
            throw HTTPFailure(kind: .modelUnavailable, status: 404, type: error.type, message: "Model id not available: \(model)")
        } catch let error as HTTPFailure where allowFormatFallback && structured && error.status == 400 && error.type == "invalid_request_error" {
            await formatSupport.disable(model)
            return try JSONDecoder().decode(AnthropicResponse.self, from: await http.send(Self.request(model: model, key: key, text: text, structured: false), progress: progress))
        }
    }
}
