import Foundation
func mediaFixturesPresent(_ names: [String]) -> Bool {
    let root = ProcessInfo.processInfo.environment["GOATLING_MEDIA"] ?? "/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media"
    return names.allSatisfy { FileManager.default.fileExists(atPath: $0.hasPrefix("/") ? $0 : root + "/" + $0) }
}
