import XCTest
@testable import ReplayOps

/// Blocks the real main thread and checks the watchdog notices, measures it,
/// and says where it was stuck. Tests run on the main thread, so the test
/// itself is the hang.
final class HangDetectorTests: XCTestCase {
  @inline(never) func spinOnMain(seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    var x = 0
    while Date() < end { x &+= 1 }
    if x == -1 { print(x) }
  }

  func testABlockedMainThreadIsReportedWithItsStack() {
    var reported: (Int, String)?
    let lock = NSLock()
    let detector = HangDetector(thresholdMs: 300) { ms, stack in
      lock.lock(); reported = (ms, stack); lock.unlock()
    }
    detector.start()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3)) // let the watchdog settle
    spinOnMain(seconds: 1.0)
    RunLoop.main.run(until: Date().addingTimeInterval(0.8)) // main answers: the hang is reported
    detector.stop()

    lock.lock(); let result = reported; lock.unlock()
    XCTAssertNotNil(result)
    XCTAssertGreaterThan(result?.0 ?? 0, 600)
    XCTAssertLessThan(result?.0 ?? 0, 1600)
    XCTAssertTrue(result?.1.contains("spinOnMain") ?? false, result?.1 ?? "no stack")
  }

  func testAResponsiveMainThreadIsNotAHang() {
    var reported = false
    let detector = HangDetector(thresholdMs: 300) { _, _ in reported = true }
    detector.start()
    RunLoop.main.run(until: Date().addingTimeInterval(1.0))
    detector.stop()
    XCTAssertFalse(reported)
  }

  func testAPausedDetectorStaysQuiet() {
    var reported = false
    let detector = HangDetector(thresholdMs: 300) { _, _ in reported = true }
    detector.start()
    detector.setPaused(true) // the app went to the background
    spinOnMain(seconds: 0.8)
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    detector.stop()
    XCTAssertFalse(reported)
  }
}
