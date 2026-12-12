import XCTest
@testable import ReplayOps

/// Telling a memory or watchdog kill from the ways an app normally ends.
final class TerminationWatchTests: XCTestCase {
  private let now = AppStanding(foreground: false, terminated: false, appVersion: "2.1", osVersion: "26.5",
                                bootTime: 1000, debugged: false, context: [:], footprintMB: nil)

  private func before(_ change: (inout AppStanding) -> Void) -> AppStanding {
    var s = now
    s.foreground = true
    s.context = ["sessionId": "s1", "seq": "4"]
    change(&s)
    return s
  }

  func testOnScreenWithNoCrashAndNoOtherReasonIsReported() {
    XCTAssertTrue(TerminationWatch.endedUnexpectedly(previous: before { _ in }, now: now, hadCrash: false))
  }

  func testEveryOrdinaryEndingIsNot() {
    XCTAssertFalse(TerminationWatch.endedUnexpectedly(previous: nil, now: now, hadCrash: false), "first launch")
    XCTAssertFalse(TerminationWatch.endedUnexpectedly(previous: before { _ in }, now: now, hadCrash: true), "a crash says it")
    XCTAssertFalse(TerminationWatch.endedUnexpectedly(previous: before { $0.foreground = false }, now: now, hadCrash: false), "background")
    XCTAssertFalse(TerminationWatch.endedUnexpectedly(previous: before { $0.terminated = true }, now: now, hadCrash: false), "terminated")
    XCTAssertFalse(TerminationWatch.endedUnexpectedly(previous: before { $0.appVersion = "2.0" }, now: now, hadCrash: false), "app update")
    XCTAssertFalse(TerminationWatch.endedUnexpectedly(previous: before { $0.osVersion = "26.4" }, now: now, hadCrash: false), "iOS update")
    XCTAssertFalse(TerminationWatch.endedUnexpectedly(previous: before { $0.bootTime = 900 }, now: now, hadCrash: false), "reboot")
    XCTAssertFalse(TerminationWatch.endedUnexpectedly(previous: before { $0.debugged = true }, now: now, hadCrash: false), "debugger")
  }

  func testTheStandingSurvivesTheDisk() throws {
    let s = before { $0.footprintMB = 812 }
    let data = try JSONEncoder().encode(s)
    XCTAssertEqual(try JSONDecoder().decode(AppStanding.self, from: data), s)
  }

  func testAReportStackListsItsBinariesForTheServer() {
    let frames = Thread.callStackReturnAddresses.prefix(5).map { UInt64(truncating: $0) }
    let stack = Symbolicator.reportStack(frames)
    XCTAssertTrue(stack.contains("Binary Images:"), stack)
    XCTAssertNotNil(stack.range(of: #"0x[0-9a-f]{16} - 0x[0-9a-f]{16} \S+ <[0-9a-f]{32}>"#, options: .regularExpression), stack)
  }
}
