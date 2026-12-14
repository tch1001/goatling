import Foundation
public typealias ProgressSink = @Sendable (Double, String) -> Void
public enum JobKind: String, Sendable { case probe, analyzeAudio, transcribe, detect, llm, export }
public struct JobState: Sendable, Equatable {
    public var fraction: Double
    public var detail: String
    public var error: String?
    public init(fraction: Double = 0, detail: String, error: String? = nil) { self.fraction = fraction; self.detail = detail; self.error = error }
}
