import XCTest
@testable import ReplayOps

/// What survives a launch that ended before its last batches were safe.
final class JournalTests: XCTestCase {
  private var dir: URL!

  override func setUp() {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("ro-journal-\(UUID().uuidString)")
  }

  private func event(_ n: Int) -> [String: Any] {
    ["type": EventType.nativeInteraction.rawValue, "timestamp": Int64(1000 + n), "data": ["n": n]]
  }

  private func numbers(_ orphan: Journal.Orphan) -> [Int] {
    orphan.events.map { $0.data["n"] as? Int ?? -1 }
  }

  func testABatchCutButNotYetSafeIsStillRecovered() {
    let journal = Journal(directory: dir)!
    journal.context = ["sessionId": "s1", "screen": "Cart"]
    journal.append(event(1))
    journal.append(event(2))
    journal.cut(nextSeq: 1) // batch 0 is in flight
    journal.append(event(3))
    journal.awaitIdle()

    // The process dies here; the next launch has a journal of its own.
    let orphans = Journal(directory: dir)!.takeOrphans()
    XCTAssertEqual(orphans.map(\.seq), [0, 1])
    XCTAssertEqual(orphans[0].context["sessionId"] as? String, "s1")
    XCTAssertEqual(orphans[0].events.first?.type, .nativeInteraction)
    XCTAssertEqual(orphans[0].events.first?.timestamp, 1001)
    XCTAssertEqual(numbers(orphans[0]), [1, 2])
    XCTAssertEqual(numbers(orphans[1]), [3])
    XCTAssertTrue(Journal(directory: dir)!.takeOrphans().isEmpty, "read once, then gone")
  }

  func testADeliveredBatchLeavesNothingBehind() {
    let journal = Journal(directory: dir)!
    journal.context = ["sessionId": "s1"]
    journal.append(event(1))
    journal.cut(nextSeq: 1)
    journal.release(0)
    journal.awaitIdle()
    XCTAssertTrue(Journal(directory: dir)!.takeOrphans().isEmpty)
  }

  func testTheRunningRecordingKeepsItsOwnSegments() {
    let journal = Journal(directory: dir)!
    journal.context = ["sessionId": "s1"]
    journal.append(event(1))
    journal.awaitIdle()
    XCTAssertTrue(journal.takeOrphans().isEmpty)
  }

  func testATornLastLineIsSkipped() throws {
    let journal = Journal(directory: dir)!
    journal.context = ["sessionId": "s1"]
    journal.append(event(1))
    journal.awaitIdle()
    let handle = try FileHandle(forWritingTo: journal.segment(0))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("{\"type\":7,\"timest".utf8))
    try handle.close()
    let orphan = try XCTUnwrap(Journal(directory: dir)!.takeOrphans().first)
    XCTAssertEqual(numbers(orphan), [1])
  }

  func testOptOutRemovesTheSegments() {
    let journal = Journal(directory: dir)!
    journal.context = ["sessionId": "s1"]
    journal.append(event(1))
    journal.discard()
    journal.append(event(2))
    journal.awaitIdle()
    XCTAssertTrue(Journal(directory: dir)!.takeOrphans().isEmpty)
  }
}
