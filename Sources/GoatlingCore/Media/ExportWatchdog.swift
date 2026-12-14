import Foundation

struct ExportStallClock: Sendable {
    var highestProgress = 0.0
    var lastAdvance: ContinuousClock.Instant
    let timeout: Duration
    init(timeout: Duration, now: ContinuousClock.Instant = .now) {
        self.timeout = timeout; self.lastAdvance = now
    }
    mutating func observe(_ value: Double, now: ContinuousClock.Instant = .now) {
        if value.isFinite, value > highestProgress + 0.00001 {
            highestProgress = value; lastAdvance = now
        }
    }
    func stalled(now: ContinuousClock.Instant = .now) -> Bool { lastAdvance.duration(to: now) >= timeout }
}
actor ExportWatchdog {
    private var clock: ExportStallClock
    private(set) var expired = false
    init(seconds: Double) { clock = .init(timeout: .seconds(seconds)) }
    func observe(_ value: Double) { clock.observe(value) }
    func check() -> Bool {
        if clock.stalled() { expired = true }
        return expired
    }
}
