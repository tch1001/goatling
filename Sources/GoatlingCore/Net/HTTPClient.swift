import Foundation
import CryptoKit

public struct HTTPFailure: Error, LocalizedError, Sendable, Equatable {
    public enum Kind: String, Sendable { case network, invalidKey, forbidden, modelUnavailable, badRequest, tooLarge, rateLimited, quota, server }
    public let kind: Kind
    public let status: Int
    public let type: String?
    public let message: String
    public var errorDescription: String? { message }
}
public actor RequestMetrics {
    public private(set) var counts: [String: Int] = [:]
    public private(set) var cacheHits: [String: Int] = [:]
    public init() {}
    public func request(_ host: String) { counts[host, default: 0] += 1 }
    public func hit(_ service: String) { cacheHits[service, default: 0] += 1 }
}
public actor RateGate {
    public static let shared = RateGate()
    private var deadlines: [String: ContinuousClock.Instant] = [:]
    private var rejected: Set<String> = []
    public init() {}
    public func deferHost(_ host: String, seconds: Double) { deadlines[host] = max(deadlines[host] ?? .now, .now.advanced(by: .seconds(max(0, seconds)))) }
    public func reject(_ credential: String) { rejected.insert(credential) }
    public func wait(host: String, credential: String) async throws {
        while true {
            try Task.checkCancellation()
            if rejected.contains(credential) { throw HTTPFailure(kind: .invalidKey, status: 401, type: nil, message: "API key rejected. Open Settings to replace it.") }
            guard let end = deadlines[host], end > .now else { return }
            try await Task.sleep(until: end, clock: .continuous)
        }
    }
}
public struct HTTPClient: Sendable {
    public let session: URLSession
    public let gate: RateGate
    public let metrics: RequestMetrics
    public let log: Log?
    private let delayScale: Double
    public init(session: URLSession = .shared, gate: RateGate = .shared, metrics: RequestMetrics = RequestMetrics(), delayScale: Double = 1, log: Log? = .shared) {
        self.session = session; self.gate = gate; self.metrics = metrics; self.delayScale = delayScale; self.log = log
    }
    public func send(_ request: URLRequest, upload: URL? = nil, progress: @escaping ProgressSink = { _, _ in }) async throws -> Data {
        let host = request.url?.host ?? "unknown"
        let credential = host + SHA256.hash(data: Data((request.value(forHTTPHeaderField: "Authorization") ?? request.value(forHTTPHeaderField: "x-api-key") ?? "").utf8)).map { String(format: "%02x", $0) }.joined()
        var retries = 0, rateRetries = 0
        while true {
            try await gate.wait(host: host, credential: credential)
            do {
                await metrics.request(host)
                let data: Data, response: URLResponse
                if let upload { (data, response) = try await session.upload(for: request, fromFile: upload, delegate: UploadProgress(sink: progress)) }
                else { (data, response) = try await session.data(for: request) }
                guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if let id = response.value(forHTTPHeaderField: "x-request-id") ?? response.value(forHTTPHeaderField: "request-id") {
                    await log?.info("HTTP \(host) \(response.statusCode), request id \(id.prefix(120))")
                }
                if (200..<300).contains(response.statusCode) { return data }
                let error = Self.failure(status: response.statusCode, data: data)
                if error.kind == .invalidKey || error.kind == .forbidden { await gate.reject(credential) }
                if error.kind == .rateLimited, rateRetries < 5 {
                    let delay = max(0, Double(response.value(forHTTPHeaderField: "retry-after") ?? "") ?? 10) * delayScale
                    await gate.deferHost(host, seconds: delay); rateRetries += 1
                    progress(0, "Rate limited, retrying in \(Int(delay)) s"); continue
                }
                if error.kind == .server, retries < 4 { try await backoff(retries, progress: progress); retries += 1; continue }
                throw error
            } catch is CancellationError { throw CancellationError() }
            catch let error as URLError {
                if Task.isCancelled || error.code == .cancelled { throw CancellationError() }
                if retries < 4 { try await backoff(retries, progress: progress); retries += 1; continue }
                throw HTTPFailure(kind: .network, status: 0, type: nil, message: "Check your connection, then Retry. \(error.localizedDescription)")
            }
        }
    }
    private func backoff(_ attempt: Int, progress: ProgressSink) async throws {
        let seconds = pow(2, Double(attempt)) * Double.random(in: 1...1.25) * delayScale
        progress(0, "Connection interrupted, retrying in \(Int(seconds)) s")
        try await Task.sleep(for: .seconds(seconds))
    }
    public static func failure(status: Int, data: Data) -> HTTPFailure {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = json?["error"] as? [String: Any]
        let type = detail?["type"] as? String, code = detail?["code"] as? String
        let serverMessage = String((detail?["message"] as? String ?? "Request failed (HTTP \(status)).").prefix(500))
        let kind: HTTPFailure.Kind, message: String
        switch status {
        case 401: kind = .invalidKey; message = "Invalid API key. Open Settings to replace it."
        case 403: kind = .forbidden; message = "API access forbidden. Check the key and account in Settings."
        case 404: kind = .modelUnavailable; message = "Model id not available. Check the configured model in Settings."
        case 413: kind = .tooLarge; message = "Request is too large."
        case 429 where code == "insufficient_quota": kind = .quota; message = "OpenAI quota exhausted."
        case 429: kind = .rateLimited; message = "Rate limited. Retry later."
        case 500, 502, 503, 504, 529: kind = .server; message = "Server temporarily unavailable. Retry."
        default: kind = .badRequest; message = serverMessage
        }
        return .init(kind: kind, status: status, type: type, message: message)
    }
}
private final class UploadProgress: NSObject, URLSessionTaskDelegate, Sendable {
    let sink: ProgressSink
    init(sink: @escaping ProgressSink) { self.sink = sink }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if totalBytesExpectedToSend > 0 { sink(Double(totalBytesSent) / Double(totalBytesExpectedToSend), "Uploading audio") }
    }
}
