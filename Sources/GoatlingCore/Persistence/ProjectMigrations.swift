import Foundation
public enum ProjectMigrations {
    public static let currentVersion = 2
    public static func version(_ data: Data) throws -> Int {
        struct Header: Decodable { let schemaVersion: Int }
        return try JSONDecoder().decode(Header.self, from: data).schemaVersion
    }
    public static func validate(_ data: Data) throws {
        let v = try version(data)
        if v > currentVersion { throw GoatlingError.newerSchema(v) }
        guard v >= 1 else { throw GoatlingError.invalid("Unsupported project schema \(v). Original retained.") }
    }
    /// Pure migration: token IDs, detector marks and all manual decisions are unchanged.
    public static func migrate(_ data: Data) throws -> Data {
        try validate(data)
        guard try version(data) < currentVersion else { return data }
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GoatlingError.invalid("Invalid project object") }
        var edit = root["edit"] as? [String: Any] ?? ["tokens": [:]]
        edit["wordTimings"] = edit["wordTimings"] ?? [String: Any]()
        edit["layouts"] = edit["layouts"] ?? [String: Any]()
        root["edit"] = edit; root["schemaVersion"] = 2
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted])
    }
}
