import Foundation
import AVFoundation
import Testing
@testable import GoatlingCore

@Test func successfulExportPublishesOnlyAfterCompletion() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("result.mp4")
    let value = try await ExportFiles.write(to: destination, overwrite: false) { partial in
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(partial.lastPathComponent == "result.partial.mp4")
        try Data("finished movie".utf8).write(to: partial)
        return 12.5
    }
    #expect(value == 12.5)
    #expect(try Data(contentsOf: destination) == Data("finished movie".utf8))
    #expect(!FileManager.default.fileExists(atPath: ExportFiles.partialURL(for: destination).path))
    #expect(!FileManager.default.fileExists(atPath: ExportFiles.lockURL(for: destination).path))
}
@Test func cancellingExportRemovesAllNewFiles() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("cancel.mp4")
    let signal = AsyncStream<Void>.makeStream()
    let task = Task {
        try await ExportFiles.write(to: destination, overwrite: false) { partial in
            try Data("incomplete".utf8).write(to: partial)
            signal.continuation.yield(())
            try await Task.sleep(for: .seconds(30))
        }
    }
    for await _ in signal.stream { break }
    task.cancel(); signal.continuation.finish()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.root.path).isEmpty)
}
@Test func cancellationAfterWriterReturnsStillDoesNotPublish() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("cancel.mov")
    let task = Task {
        try await ExportFiles.write(to: destination, overwrite: false) { partial in
            try Data("complete but cancelled".utf8).write(to: partial)
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.root.path).isEmpty)
}
@Test func failedExportPreservesExistingDestination() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("existing.mov")
    let original = Data("existing movie".utf8); try original.write(to: destination)
    await #expect(throws: GoatlingError.self) {
        try await ExportFiles.write(to: destination, overwrite: true) { partial in
            try Data("incomplete".utf8).write(to: partial)
            throw GoatlingError.invalid("Simulated encoder failure")
        }
    }
    #expect(try Data(contentsOf: destination) == original)
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.root.path) == ["existing.mov"])
}
@Test func successfulOverwriteIsAtomicAndExplicit() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("existing.mp4")
    try Data("old".utf8).write(to: destination)
    await #expect(throws: GoatlingError.self) {
        try await ExportFiles.write(to: destination, overwrite: false) { _ in Issue.record("Should refuse before encoding") }
    }
    try await ExportFiles.write(to: destination, overwrite: true) { partial in
        #expect(try Data(contentsOf: destination) == Data("old".utf8))
        try Data("new".utf8).write(to: partial)
    }
    #expect(try Data(contentsOf: destination) == Data("new".utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.root.path) == ["existing.mp4"])
}
@Test func stalePartialIsNeverDeletedByAnotherExport() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("existing.mp4")
    let partial = ExportFiles.partialURL(for: destination), original = Data("another job".utf8)
    try original.write(to: partial)
    await #expect(throws: GoatlingError.self) {
        try await ExportFiles.write(to: destination, overwrite: false) { _ in Issue.record("Should refuse a partial collision") }
    }
    #expect(try Data(contentsOf: partial) == original)
    #expect(!FileManager.default.fileExists(atPath: ExportFiles.lockURL(for: destination).path))
}
@Test func concurrentDestinationReservationIsExclusive() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("exclusive.mp4")
    try await ExportFiles.write(to: destination, overwrite: false) { partial in
        await #expect(throws: GoatlingError.self) {
            try await ExportFiles.write(to: destination, overwrite: true) { _ in Issue.record("Second writer entered") }
        }
        #expect(FileManager.default.fileExists(atPath: ExportFiles.lockURL(for: destination).path))
        try Data("first writer".utf8).write(to: partial)
    }
    #expect(try Data(contentsOf: destination) == Data("first writer".utf8))
}
@Test func emptyExportIsNotPublished() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("empty.mp4")
    await #expect(throws: GoatlingError.self) {
        try await ExportFiles.write(to: destination, overwrite: false) { try Data().write(to: $0) }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.root.path).isEmpty)
}
@Test func diskEstimateUsesKeptFractionsAndSafetyMargin() {
    var a = fixtureClip(duration: 10), b = fixtureClip(duration: 20)
    a.media.fingerprint.fileSize = 1000; b.media.fingerprint.fileSize = 2000
    let map = TimelineMap(durations: [10,20], keepRanges: [[.init(0,5)],[.init(0,5)]])
    #expect(ExportPreflight.estimatedBytes(clips: [a,b], map: map) == 1200)
    #expect(DiskPreflight(estimatedBytes:1200,availableBytes:1199).isLow)
    #expect(!DiskPreflight(estimatedBytes:1200,availableBytes:1200).isLow)
    #expect(!DiskPreflight(estimatedBytes:1200,availableBytes:nil).isLow)
}
@Test func exportRefusesSourcePathsAliasesMissingMediaAndEmptyTimeline() throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let source = paths.root.appendingPathComponent("source.mov")
    try Data("source".utf8).write(to: source)
    var clip = fixtureClip(); clip.media.path = source.path
    let map = TimelineMap(durations:[10],keepRanges:[[.init(0,10)]])
    #expect(throws: GoatlingError.self) { try ExportPreflight.validate(destination:source,clips:[clip],map:map) }
    let alias = paths.root.appendingPathComponent("alias.mov")
    try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:source)
    #expect(throws: GoatlingError.self) { try ExportPreflight.validate(destination:alias,clips:[clip],map:map) }
    let hardlink = paths.root.appendingPathComponent("linked.mov")
    try FileManager.default.linkItem(at:source,to:hardlink)
    #expect(throws: GoatlingError.self) { try ExportPreflight.validate(destination:hardlink,clips:[clip],map:map) }
    let output = paths.root.appendingPathComponent("out.mp4")
    try ExportPreflight.validate(destination:output,clips:[clip],map:map)
    #expect(throws: GoatlingError.self) { try ExportPreflight.validate(destination:output,clips:[clip],map:.init(durations:[10],keepRanges:[[]])) }
    clip.media.path = paths.root.appendingPathComponent("missing.mov").path
    #expect(throws: GoatlingError.self) { try ExportPreflight.validate(destination:output,clips:[clip],map:map) }
}
@Test func everyPresetReencodesAndBothContainersAreNative() {
    #expect(Preset.allCases.count == 4)
    #expect(Preset.allCases.allSatisfy { Exporter.presetName($0) != AVAssetExportPresetPassthrough })
    #expect(Exporter.presetName(.hevcSource) == AVAssetExportPresetHEVCHighestQuality)
    #expect(Exporter.fileType(.mp4) == .mp4)
    #expect(Exporter.fileType(.mov) == .mov)
}

@Test func brokenPartialSymlinkIsPreserved() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at:paths.root) }
    let destination = paths.root.appendingPathComponent("out.mp4"), partial = ExportFiles.partialURL(for: paths.root.appendingPathComponent("out.mp4"))
    let missing = paths.root.appendingPathComponent("missing")
    try FileManager.default.createSymbolicLink(at:partial,withDestinationURL:missing)
    await #expect(throws: GoatlingError.self) {
        try await ExportFiles.write(to:destination,overwrite:false) { _ in Issue.record("Must not follow a preexisting partial symlink") }
    }
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath:partial.path) == missing.path)
}

@Test func cancellingReplacementPreservesExistingMovie() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at:paths.root) }
    let destination = paths.root.appendingPathComponent("keep.mp4")
    let original = Data("previous successful export".utf8)
    try original.write(to:destination)
    let signal = AsyncStream<Void>.makeStream()
    let task = Task {
        try await ExportFiles.write(to:destination,overwrite:true) { partial in
            try Data("unfinished replacement".utf8).write(to:partial)
            signal.continuation.yield(())
            try await Task.sleep(for:.seconds(30))
        }
    }
    for await _ in signal.stream { break }
    task.cancel(); signal.continuation.finish()
    await #expect(throws:CancellationError.self) { try await task.value }
    #expect(try Data(contentsOf:destination) == original)
    #expect(try FileManager.default.contentsOfDirectory(atPath:paths.root.path) == ["keep.mp4"])
}

@Test func deadReservationAndEncoderScratchAreReclaimed() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("retry.mp4")
    let partial = ExportFiles.partialURL(for: destination)
    try Data("aborted".utf8).write(to: partial)
    try Data("{\"pid\":99999999}".utf8).write(to: ExportFiles.lockURL(for: destination))
    let scratch = URL(fileURLWithPath: partial.path + ".sb-old")
    try Data("encoder scratch".utf8).write(to: scratch)
    try await ExportFiles.write(to: destination, overwrite: false) { output in
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
        try Data("recovered".utf8).write(to: output)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.root.path) == ["retry.mp4"])
}
@Test func watchdogMeasuresProgressNotRepeatedCallbacks() {
    let start = ContinuousClock.now
    var clock = ExportStallClock(timeout: .seconds(60), now: start)
    clock.observe(0.5, now: start.advanced(by: .seconds(30)))
    clock.observe(0.5, now: start.advanced(by: .seconds(80)))
    #expect(!clock.stalled(now: start.advanced(by: .seconds(89))))
    #expect(clock.stalled(now: start.advanced(by: .seconds(90))))
    clock.observe(0.6, now: start.advanced(by: .seconds(90)))
    #expect(!clock.stalled(now: start.advanced(by: .seconds(100))))
}

@Test func cancellationRemovesNativeSiblingScratchFile() async throws {
    let paths = try tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
    let destination = paths.root.appendingPathComponent("cancel.mp4")
    await #expect(throws: CancellationError.self) {
        try await ExportFiles.write(to: destination, overwrite: false) { partial in
            try Data("partial".utf8).write(to: partial)
            try Data("scratch".utf8).write(to: URL(fileURLWithPath: partial.path + ".sb-encoder"))
            throw CancellationError()
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.root.path).isEmpty)
}

@Test func unreliableHEVCIsHiddenFromUIButRetainedForDiagnostics() {
    #expect(!Preset.availableInUI.contains(.hevcSource))
    #expect(Preset.allCases.contains(.hevcSource))
}
