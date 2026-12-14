import Foundation
public struct TimeSpan: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var duration: Double { max(0, end - start) }
    public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
}
public struct TimelineSegment: Codable, Sendable, Equatable {
    public let clipIndex: Int
    public let srcStart: Double
    public let srcEnd: Double
    public let joinedStart: Double
    public let outStart: Double
    public var outEnd: Double { outStart + srcEnd - srcStart }
}
public struct TimelineMap: Codable, Sendable, Equatable {
    public let segments: [TimelineSegment]
    public let clipJoinedOffsets: [Double]
    public let clipDurations: [Double]
    public let joinedDuration: Double
    public let outputDuration: Double
    public init(durations: [Double], keepRanges: [[TimeSpan]], crossfadeDuration: Double = 0) {
        var offsets: [Double] = [], result: [TimelineSegment] = []
        var joined = 0.0, output = 0.0
        for (clip, duration) in durations.enumerated() {
            offsets.append(joined)
            for range in keepRanges.indices.contains(clip) ? keepRanges[clip] : [] {
                let a = max(0, min(duration, range.start)), b = max(0, min(duration, range.end))
                if b > a {
                    if let previous = result.last, previous.clipIndex != clip || abs(previous.srcEnd - a) > 1e-8 {
                        output -= min(max(0, crossfadeDuration), (b - a) / 2, (previous.srcEnd - previous.srcStart) / 2)
                    }
                    result.append(.init(clipIndex: clip, srcStart: a, srcEnd: b, joinedStart: joined + a, outStart: output))
                    output += b - a
                }
            }
            joined += max(0, duration)
        }
        segments = result; clipJoinedOffsets = offsets; clipDurations = durations
        joinedDuration = joined; outputDuration = output
    }
    // First segment whose source end is after the requested time. Half-open segments
    // give a cut boundary to the next kept range; the final endpoint is special-cased.
    private func sourceIndex(_ t: Double, clip: Int) -> Int {
        lowerBound(segments.count) { segments[$0].clipIndex > clip || (segments[$0].clipIndex == clip && segments[$0].srcEnd > t) }
    }
    public func output(forSource t: Double, clip: Int) -> Double? {
        let i = sourceIndex(t, clip: clip)
        if i < segments.count {
            let s = segments[i]
            if s.clipIndex == clip, t >= s.srcStart { return s.outStart + t - s.srcStart }
        }
        if let s = segments.last, s.clipIndex == clip, t == s.srcEnd { return outputDuration }
        return nil
    }
    public func outputSnapped(forSource t: Double, clip: Int) -> Double {
        if let output = output(forSource: t, clip: clip) { return output }
        let i = sourceIndex(t, clip: clip)
        return i < segments.count ? segments[i].outStart : outputDuration
    }
    public func source(forOutput value: Double) -> (clip: Int, t: Double) {
        guard !segments.isEmpty else { return (0, 0) }
        let o = min(max(0, value), outputDuration)
        let i = min(segments.count - 1, lowerBound(segments.count) { segments[$0].outEnd > o })
        let s = segments[i]
        return (s.clipIndex, min(s.srcEnd, s.srcStart + o - s.outStart))
    }
    public func joined(forSource t: Double, clip: Int) -> Double {
        guard clipJoinedOffsets.indices.contains(clip) else { return joinedDuration }
        return clipJoinedOffsets[clip] + max(0, min(clipDurations[clip], t))
    }
    public func source(forJoined value: Double) -> (clip: Int, t: Double) {
        guard !clipJoinedOffsets.isEmpty else { return (0, 0) }
        let j = max(0, min(joinedDuration, value))
        let i = min(clipJoinedOffsets.count - 1, lowerBound(clipJoinedOffsets.count) { clipJoinedOffsets[$0] + clipDurations[$0] > j })
        return (i, min(clipDurations[i], j - clipJoinedOffsets[i]))
    }
}
private func lowerBound(_ count: Int, _ predicate: (Int) -> Bool) -> Int {
    var low = 0, high = count
    while low < high { let mid = (low + high) / 2; if predicate(mid) { high = mid } else { low = mid + 1 } }
    return low
}
