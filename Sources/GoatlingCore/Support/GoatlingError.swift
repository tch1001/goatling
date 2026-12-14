import Foundation
public enum GoatlingError: Error, LocalizedError, Sendable {
    case invalid(String), newerSchema(Int), unrecoverable(String), missingMedia(String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let s), .unrecoverable(let s): s
        case .newerSchema(let v): "Made by a newer Goatling (schema \(v)). The file has not been changed."
        case .missingMedia(let s): "Missing media: \(s)"
        }
    }
}
public enum JSONCoding {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e
    }
    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
}
