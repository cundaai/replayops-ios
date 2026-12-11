import XCTest
@testable import ReplayOps

/// Frame pacing and launch time: numbers a team will compare with Android
/// vitals and Xcode Organizer, so the edges matter.
final class PerformanceTests: XCTestCase {
  func testOnTimeFramesAreNeitherSlowNorFrozen() {
    var s = FrameStats()
    for _ in 0..<60 { s.record(delta: 1.0 / 60, expected: 1.0 / 60) }
    XCTAssertEqual(s.total, 60)
    XCTAssertEqual(s.slow, 0)
    XCTAssertEqual(s.frozen, 0)
    XCTAssertEqual(s.slowPercent, 0)
  }

  func testAStutterIsSlowAndAFreezeIsFrozen() {
    var s = FrameStats()
    s.record(delta: 0.050, expected: 1.0 / 60) // three frames dropped
    s.record(delta: 0.900, expected: 1.0 / 60) // the app looked stuck
    s.record(delta: 1.0 / 60, expected: 1.0 / 60)
    s.record(delta: 1.0 / 60, expected: 1.0 / 60)
    XCTAssertEqual(s.slow, 1)
    XCTAssertEqual(s.frozen, 1)
    XCTAssertEqual(s.slowPercent, 50)
  }

  func testA120HzFrameIsJudgedAgainst120Hz() {
    var s = FrameStats()
    s.record(delta: 1.0 / 60, expected: 1.0 / 120) // 16 ms on a ProMotion screen is a dropped frame
    XCTAssertEqual(s.slow, 1)
  }

  func testTimeAwayIsNotAFrame() {
    var s = FrameStats()
    s.record(delta: 12, expected: 1.0 / 60) // returned from the background
    XCTAssertEqual(s.total, 0)
    XCTAssertEqual(s.frozen, 0)
  }

  func testTheFpsWindowResets() {
    var s = FrameStats()
    for _ in 0..<10 { s.record(delta: 1.0 / 60, expected: 1.0 / 60) }
    XCTAssertEqual(s.takeWindow(), 10)
    XCTAssertEqual(s.takeWindow(), 0)
    XCTAssertEqual(s.total, 10)
  }

  func testLaunchTimeIsMeasuredFromProcessStart() {
    let start = Date(timeIntervalSince1970: 1000)
    XCTAssertEqual(ProcessProbe.launchDurationMs(processStart: start, firstScreen: start.addingTimeInterval(1.25),
                                                 prewarmed: false), 1250)
  }

  func testAPrewarmedOrLateLaunchIsNotReported() {
    let start = Date(timeIntervalSince1970: 1000)
    XCTAssertNil(ProcessProbe.launchDurationMs(processStart: start, firstScreen: start.addingTimeInterval(1),
                                               prewarmed: true))
    XCTAssertNil(ProcessProbe.launchDurationMs(processStart: start, firstScreen: start.addingTimeInterval(45),
                                               prewarmed: false))
    XCTAssertNil(ProcessProbe.launchDurationMs(processStart: nil, firstScreen: start, prewarmed: false))
  }

  func testTheProcessStartAndFootprintCanBeRead() {
    XCTAssertNotNil(ProcessProbe.startDate())
    XCTAssertGreaterThan(ProcessProbe.footprintMB() ?? 0, 0)
  }
}
