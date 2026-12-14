import Foundation
import SwiftUI
if CommandLine.arguments.dropFirst().first == "--headless" {
    do { try await Headless.run(Array(CommandLine.arguments.dropFirst(2))) }
    catch {
        let ns = error as NSError
        let underlying = ns.userInfo[NSUnderlyingErrorKey].map { String(describing: $0) } ?? ""
        FileHandle.standardError.write(Data("Goatling: \(ns.localizedDescription) [\(ns.domain) \(ns.code)] \(underlying)\n".utf8))
        exit(1)
    }
} else {
    GoatlingApp.main()
}
