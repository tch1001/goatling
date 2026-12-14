import Foundation
import os

/// Opt-in aggregate timings (no transcript, paths or credentials). Signposts remain
/// available in Instruments; GOATLING_EDITOR_METRICS=1 prints each 120-sample window.
public enum EditorMetrics {
    private static let log = OSLog(subsystem: "com.goatling.app", category: "Editor")
    private static let enabled = ProcessInfo.processInfo.environment["GOATLING_EDITOR_METRICS"] == "1"
    @MainActor private static var samples: [String: [Double]] = [:]
    public static func begin() -> ContinuousClock.Instant { .now }
    @MainActor public static func end(_ name: String, _ began: ContinuousClock.Instant) {
        let d = began.duration(to: .now).components
        let ms = Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
        os_signpost(.event, log: log, name: "Editor update", "%{public}s %.3f ms", name, ms)
        guard enabled else { return }
        samples[name, default: []].append(ms)
        if let values = samples[name], values.count >= 120 {
            let sorted = values.sorted()
            FileHandle.standardError.write(Data(String(format: "EDITOR_PERF %@ n=%d median=%.3fms p95=%.3fms max=%.3fms\n", name, values.count, sorted[values.count / 2], sorted[values.count * 95 / 100], sorted.last ?? 0).utf8))
            samples[name] = []
        }
    }
}
