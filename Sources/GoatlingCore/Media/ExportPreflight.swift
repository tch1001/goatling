import Foundation

public struct DiskPreflight: Codable, Sendable, Equatable {
    public let estimatedBytes: Int64
    public let availableBytes: Int64?
    public var isLow: Bool { availableBytes.map { $0 < estimatedBytes } ?? false }
    public init(estimatedBytes: Int64, availableBytes: Int64?) {
        self.estimatedBytes = estimatedBytes; self.availableBytes = availableBytes
    }
}
public enum ExportPreflight {
    public static func estimatedBytes(clips: [Clip], map: TimelineMap) -> Int64 {
        var kept = [Double](repeating: 0, count: clips.count)
        for segment in map.segments where kept.indices.contains(segment.clipIndex) {
            kept[segment.clipIndex] += segment.srcEnd - segment.srcStart
        }
        let estimate = zip(clips, kept).reduce(0.0) { total, pair in
            let fraction = pair.0.duration > 0 ? min(1, max(0, pair.1 / pair.0.duration)) : 0
            return total + Double(max(0, pair.0.media.fingerprint.fileSize)) * fraction
        } * 1.2
        return Int64(min(Double(Int64.max - 2048), ceil(estimate)))
    }
    public static func check(destination: URL, clips: [Clip], map: TimelineMap) -> DiskPreflight {
        let values = try? destination.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return .init(estimatedBytes: estimatedBytes(clips: clips, map: map),
                     availableBytes: values?.volumeAvailableCapacityForImportantUsage)
    }
    public static func validate(destination: URL, clips: [Clip], map: TimelineMap) throws {
        guard destination.isFileURL else { throw GoatlingError.invalid("Choose a local export destination.") }
        guard map.outputDuration > 0 else { throw GoatlingError.invalid("Nothing left to play.") }
        let missing = clips.filter { !FileManager.default.fileExists(atPath: $0.media.path) }
        guard missing.isEmpty else { throw GoatlingError.missingMedia(missing.map(\.displayName).joined(separator: ", ")) }
        let outputs = [destination, ExportFiles.partialURL(for: destination), ExportFiles.lockURL(for: destination)]
        for clip in clips {
            let source = URL(fileURLWithPath: clip.media.path).standardizedFileURL.resolvingSymlinksInPath()
            for output in outputs {
                if output.standardizedFileURL.resolvingSymlinksInPath() == source || sameFile(source, output) {
                    throw GoatlingError.invalid("Export cannot replace a source clip. Choose another destination.")
                }
            }
        }
    }
    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        guard let left = try? FileManager.default.attributesOfItem(atPath: a.path),
              let right = try? FileManager.default.attributesOfItem(atPath: b.path),
              let li = left[.systemFileNumber] as? NSNumber, let ri = right[.systemFileNumber] as? NSNumber,
              let ld = left[.systemNumber] as? NSNumber, let rd = right[.systemNumber] as? NSNumber else { return false }
        return li == ri && ld == rd
    }
}
