import Foundation
import Synchronization
@testable import GoatlingCore

final class HTTPFixture: Sendable {
    struct Reply: Sendable { var status = 200; var body: String; var headers: [String: String] = [:] }
    struct State { var replies: [Reply]; var requests: [URLRequest] = []; var bodies: [Data] = [] }
    let state: Mutex<State>
    init(_ replies: [Reply]) { state = Mutex(State(replies: replies)) }
    func answer(_ request: URLRequest) -> Reply {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream { stream.open(); defer { stream.close() }; var buffer = [UInt8](repeating: 0, count: 8192)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(contentsOf: buffer.prefix(n)) }
        }
        return state.withLock { s in s.requests.append(request); s.bodies.append(body); return s.replies.isEmpty ? Reply(status: 500, body: "{}") : s.replies.removeFirst() }
    }
    var count: Int { state.withLock { $0.requests.count } }
    func client() -> HTTPClient {
        let id = UUID().uuidString
        FixtureProtocol.fixtures.withLock { $0[id] = self }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture-ID": id]
        return HTTPClient(session: URLSession(configuration: config), gate: RateGate(), delayScale: 0, log: nil)
    }
}
final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static let fixtures = Mutex<[String: HTTPFixture]>([:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let id = request.value(forHTTPHeaderField: "X-Fixture-ID"), let fixture = Self.fixtures.withLock({ $0[id] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let reply = fixture.answer(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
