import Testing
@testable import GoatlingCore
@Test func keptTimesRoundTripAndCutTimesSnap() {
    let m = TimelineMap(durations: [10,0,5], keepRanges: [[.init(1,3),.init(5,8)],[],[.init(0,2)]])
    #expect(m.joinedDuration == 15); #expect(m.outputDuration == 7)
    for (clip, t) in [(0,1.2),(0,2.8),(0,5.0),(0,7.9),(2,0.1),(2,1.8)] {
        let output = m.output(forSource: t, clip: clip)!
        let back = m.source(forOutput: output)
        #expect(back.clip == clip); #expect(abs(back.t - t) < 1e-9)
    }
    #expect(m.output(forSource: 4, clip: 0) == nil)
    #expect(m.outputSnapped(forSource: 4, clip: 0) == 2)
    #expect(m.outputSnapped(forSource: 9, clip: 0) == 5)
    #expect(m.source(forOutput: 2).t == 5)
    #expect(m.joined(forSource: 1, clip: 2) == 11)
}
@Test func emptyTimelineIsSafe() {
    let m = TimelineMap(durations: [10], keepRanges: [[]])
    #expect(m.outputDuration == 0)
    #expect(m.output(forSource: 3,clip: 0) == nil)
    #expect(m.outputSnapped(forSource: 3,clip: 0) == 0)
    #expect(m.source(forOutput: 0).t == 0)
    #expect(TimelineMap(durations: [],keepRanges: []).source(forJoined: 1).t == 0)
}

@Test func crossfadeMapAccountsForOverlapAndKeepsSourceMapping() {
    let map = TimelineMap(durations: [10], keepRanges: [[.init(0, 2), .init(4, 7), .init(8, 10)]], crossfadeDuration: 0.1)
    #expect(abs(map.outputDuration - 6.8) < 1e-9)
    #expect(abs(map.segments[1].outStart - 1.9) < 1e-9)
    #expect(abs(map.output(forSource: 5, clip: 0)! - 2.9) < 1e-9)
    #expect(abs(map.source(forOutput: 2.9).t - 5) < 1e-9)
}
