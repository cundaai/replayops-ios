#if canImport(UIKit)
import XCTest
@testable import ReplayOps

/// The SDK's own traffic stays out of the app's network log: its uploads, its
/// Live socket (whose address carries the project key) and any WebSocket.
final class NetworkCaptureTests: XCTestCase {
  override func setUp() {
    NetworkCapturingProtocol.onRequest = { _, _, _, _, _ in }
    NetworkCapturingProtocol.ownEndpoint = "https://replayops.example"
  }

  override func tearDown() {
    NetworkCapturingProtocol.onRequest = nil
    NetworkCapturingProtocol.ownEndpoint = nil
  }

  private func canInit(_ url: String) -> Bool {
    NetworkCapturingProtocol.canInit(with: URLRequest(url: URL(string: url)!))
  }

  func testAppRequestsAreRecorded() {
    XCTAssertTrue(canInit("https://api.shop.example/cart?id=4"))
    XCTAssertTrue(canInit("http://10.0.2.2:8080/health"))
  }

  func testTheSdksOwnTrafficIsNot() {
    XCTAssertFalse(canInit("https://replayops.example/v1/collect"))
    XCTAssertFalse(canInit("https://REPLAYOPS.example/api/anything"))
    XCTAssertFalse(canInit("wss://replayops.example/ws/live?key=ro_live_secret"))
    // A self-hosted collector on another host still keeps its own paths out.
    XCTAssertFalse(canInit("https://collector.other.example/v1/collect"))
  }

  func testWebSocketsAreNeverProxied() {
    XCTAssertFalse(canInit("wss://chat.shop.example/socket"))
    XCTAssertFalse(canInit("ws://localhost:4011/ws/live?key=k"))
  }

  func testSameHostOnAnotherPortIsTheApps() {
    NetworkCapturingProtocol.ownEndpoint = "http://localhost:4011"
    XCTAssertFalse(canInit("http://localhost:4011/v1/collect"))
    XCTAssertTrue(canInit("http://localhost:3000/api/orders"))
  }

  func testNothingIsRecordedWhileNotRecording() {
    NetworkCapturingProtocol.onRequest = nil
    XCTAssertFalse(canInit("https://api.shop.example/cart"))
  }

  func testTheSdksSessionsDoNotCarryTheProtocol() {
    NetworkCapturingProtocol.hookSessionConfigurations()
    let appConfig = URLSessionConfiguration.default
    XCTAssertTrue(appConfig.protocolClasses?.contains { $0 == NetworkCapturingProtocol.self } ?? false,
                  "an app's own session is covered")
    for own in [NetworkCapturingProtocol.excluded(.default), NetworkCapturingProtocol.excluded(.ephemeral)] {
      XCTAssertFalse(own.protocolClasses?.contains { $0 == NetworkCapturingProtocol.self } ?? false)
    }
  }

  func testDefaultPortsMatchTheEndpoint() {
    XCTAssertFalse(canInit("https://replayops.example:443/api/x"))
    NetworkCapturingProtocol.ownEndpoint = "http://collector.local:80"
    XCTAssertFalse(canInit("http://collector.local/health"))
    XCTAssertTrue(canInit("http://collector.local:8080/health"))
  }

  func testRecordedUrlsKeepQueryNamesAndMaskValues() {
    XCTAssertEqual(NetworkCapturingProtocol.redacted("ws://localhost:4100/ws/live?key=ro_live_secret"),
                   "ws://localhost:4100/ws/live?key=***")
    XCTAssertEqual(NetworkCapturingProtocol.redacted("https://api.shop.example/x?email=a%40b.co&token=abc&empty=&flag"),
                   "https://api.shop.example/x?email=***&token=***&empty=&flag")
    XCTAssertEqual(NetworkCapturingProtocol.redacted("https://ann:pw@api.shop.example/cart/4#access_token=1"),
                   "https://api.shop.example/cart/4")
    XCTAssertEqual(NetworkCapturingProtocol.redacted("https://api.shop.example/cart/4"),
                   "https://api.shop.example/cart/4")
  }

  func testAFatalErrorNotedByAnotherRuntimeNamesTheCrash() {
    let report = CrashReport.parse(["replayops-crash 1", "signal 6 SIGABRT", "reason-begin",
                                    "System.InvalidOperationException: cart is empty", "\tat Shop.Cart.Pay(Cart.cs:12)",
                                    "reason-end", "frames", "images", "end"].joined(separator: "\n"))
    XCTAssertEqual(report?.message, "System.InvalidOperationException: cart is empty")
    XCTAssertEqual(report?.kind, "crash")
    XCTAssertTrue(report?.stack { _, _ in nil }.hasPrefix("\tat Shop.Cart.Pay(Cart.cs:12)") ?? false)
  }
}

final class RecordRequestTests: XCTestCase {
  override func tearDown() {
    NetworkCapturingProtocol.onRequest = nil
    NetworkCapturingProtocol.ownEndpoint = nil
  }

  func testRecordsARequestFromAnotherHttpStackWithItsValuesMasked() {
    var got: [(String, String, Int, Int, String?)] = []
    NetworkCapturingProtocol.onRequest = { got.append(($0, $1, $2, $3, $4)) }
    ReplayOps.recordRequest(method: "post", url: "https://api.shop.example/cart?key=secret&x=1", status: 201, durationMs: 42)
    XCTAssertEqual(got.count, 1)
    XCTAssertEqual(got.first?.0, "POST")
    XCTAssertEqual(got.first?.1, "https://api.shop.example/cart?key=***&x=***")
    XCTAssertEqual(got.first?.2, 201)
    XCTAssertEqual(got.first?.3, 42)
  }

  func testLeavesOutTheReplayOpsEndpoint() {
    var count = 0
    NetworkCapturingProtocol.onRequest = { _, _, _, _, _ in count += 1 }
    NetworkCapturingProtocol.ownEndpoint = "https://replayops.ai"
    ReplayOps.recordRequest(method: "GET", url: "https://replayops.ai/v1/config", status: 200, durationMs: 5)
    XCTAssertEqual(count, 0)
  }
}
#endif
