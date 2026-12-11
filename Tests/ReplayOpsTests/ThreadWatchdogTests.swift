import XCTest
@testable import ReplayOps

/// A thread that beats on its own (Dart UI isolate, JS thread) and stops.
final class ThreadWatchdogTests: XCTestCase {
  private var nowMs: UInt64 = 0
  private var hangs: [Int] = []
  private var watchdog: ThreadWatchdog!

  override func setUp() {
    nowMs = 0
    hangs = []
    watchdog = ThreadWatchdog(thresholdMs: 2_000, clock: { [unowned self] in nowMs * 1_000_000 }) { [unowned self] in
      hangs.append($0)
    }
  }

  private func beat(at ms: UInt64) { nowMs = ms; watchdog.beat() }

  func testSteadyBeatsAreNotAHang() {
    for t in stride(from: UInt64(0), through: 10_000, by: 250) { beat(at: t) }
    XCTAssertEqual(hangs, [])
  }

  func testALongGapIsReportedWithItsLengthWhenTheThreadRecovers() {
    beat(at: 0); beat(at: 250)
    beat(at: 250 + 3_250)
    XCTAssertEqual(hangs, [3_000])
  }

  func testAGapJustUnderTheThresholdIsNot() {
    beat(at: 0); beat(at: 2_000)
    XCTAssertEqual(hangs, [])
  }

  func testTheBackgroundIsNotAHang() {
    beat(at: 0)
    watchdog.pause()
    beat(at: 60_000)
    beat(at: 60_250)
    XCTAssertEqual(hangs, [])
  }

  func testASuspendedProcessStartsTheCountOver() {
    beat(at: 0)
    nowMs = 30_000; watchdog.processResumed()
    beat(at: 30_200)
    XCTAssertEqual(hangs, [])
  }
}

final class HangArbiterTests: XCTestCase {
  private var later: [() -> Void] = []
  private var emitted: [(String, Int, String)] = []
  private var arbiter: HangArbiter!

  override func setUp() {
    later = []
    emitted = []
    arbiter = HangArbiter(schedule: { [unowned self] _, block in later.append(block) }) { [unowned self] t, ms, stack in
      emitted.append((t, ms, stack))
    }
  }

  private func settle() { let l = later; later = []; l.forEach { $0() } }

  func testOneFreezeSeenByBothWatchdogsIsOneReportWithTheDartNameAndTheMainStack() {
    arbiter.submit(thread: "main thread", endMs: 10_000, durationMs: 3_000, stack: "0 Foo")
    arbiter.submit(thread: "Dart UI isolate", endMs: 10_040, durationMs: 2_750, stack: "")
    settle()
    XCTAssertEqual(emitted.map(\.0), ["Dart UI isolate"])
    XCTAssertEqual(emitted.first?.1, 3_000)
    XCTAssertEqual(emitted.first?.2, "0 Foo")
  }

  func testAMainThreadHangAloneKeepsItsName() {
    arbiter.submit(thread: "main thread", endMs: 10_000, durationMs: 3_000, stack: "0 Foo")
    settle()
    XCTAssertEqual(emitted.map(\.0), ["main thread"])
  }

  func testSeparateFreezesAreSeparateReports() {
    arbiter.submit(thread: "main thread", endMs: 10_000, durationMs: 3_000, stack: "0 Foo")
    arbiter.submit(thread: "JS thread", endMs: 20_000, durationMs: 2_500, stack: "")
    settle()
    XCTAssertEqual(emitted.map(\.0), ["main thread", "JS thread"])
  }
}
