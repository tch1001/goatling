import Testing
import Foundation
@testable import GoatlingCore
@Test func projectPathsAreStable() {
    let id = UUID()
    #expect(AppPaths(root: URL(fileURLWithPath: "/tmp/goatling-tests")).project(id).lastPathComponent == id.uuidString)
}
