import XCTest
@testable import ReplayOps

/// What is kept on disk while the phone is offline, and when it is let go.
final class OutboxTests: XCTestCase {
  private func makeOutbox(max: Int = 30) -> Outbox {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ro-outbox-\(UUID().uuidString)")
    return Outbox(directory: dir, maxFiles: max)!
  }

  func testBatchesComeBackOldestFirst() {
    let box = makeOutbox()
    box.save(Data("a".utf8))
    Thread.sleep(forTimeInterval: 0.002)
    box.save(Data("b".utf8))
    let contents = box.list().compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    XCTAssertEqual(contents, ["a", "b"])
  }

  func testALongOfflineStretchKeepsTheNewest() {
    let box = makeOutbox(max: 3)
    for i in 0..<5 {
      box.save(Data("\(i)".utf8))
      Thread.sleep(forTimeInterval: 0.002)
    }
    let contents = box.list().compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    XCTAssertEqual(contents, ["2", "3", "4"])
  }

  func testASentBatchIsRemoved() {
    let box = makeOutbox()
    let url = box.save(Data("x".utf8))!
    box.remove(url)
    XCTAssertTrue(box.list().isEmpty)
  }

  func testOnlyTransientFailuresAreRetried() {
    XCTAssertTrue(Transport.isRetriable(status: 0, failed: true))   // offline
    XCTAssertTrue(Transport.isRetriable(status: 503, failed: false))
    XCTAssertTrue(Transport.isRetriable(status: 429, failed: false))
    XCTAssertFalse(Transport.isRetriable(status: 401, failed: false)) // bad key: retrying repeats it
    XCTAssertFalse(Transport.isRetriable(status: 202, failed: false))
  }

  func testAFailingBatchWaitsLongerEachTime() {
    var now: Int64 = 1_000_000_000_000
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ro-outbox-\(UUID().uuidString)")
    let box = Outbox(directory: dir, clock: { now })!
    let file = box.directory.appendingPathComponent(String(format: "%013lld-a.json", now))
    try? Data("x".utf8).write(to: file)
    XCTAssertEqual(box.due(baseDelayMs: 10_000).count, 1)
    box.failed(file)
    now += 5_000; XCTAssertEqual(box.due(baseDelayMs: 10_000).count, 0)
    now += 5_000; XCTAssertEqual(box.due(baseDelayMs: 10_000).count, 1)
    box.failed(file)
    now += 15_000; XCTAssertEqual(box.due(baseDelayMs: 10_000).count, 0)
    now += 5_000; XCTAssertEqual(box.due(baseDelayMs: 10_000).count, 1)
  }

  func testABatchOlderThanThreeDaysIsLetGo() {
    var now: Int64 = 1_000_000_000_000
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ro-outbox-\(UUID().uuidString)")
    let box = Outbox(directory: dir, clock: { now })!
    try? Data("x".utf8).write(to: box.directory.appendingPathComponent(String(format: "%013lld-a.json", now)))
    now += 3 * 24 * 3_600_000 + 1
    XCTAssertEqual(box.due(baseDelayMs: 10_000).count, 0)
    XCTAssertTrue(box.list().isEmpty)
  }
}
