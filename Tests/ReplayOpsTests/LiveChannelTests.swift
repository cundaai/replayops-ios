#if canImport(UIKit)
import XCTest
@testable import ReplayOps

/// The Live socket's address and session: the collector's host, port and path
/// prefix survive, and the network recorder never sits in front of the socket.
final class LiveChannelTests: XCTestCase {
  private func url(_ endpoint: String, key: String = "ro_live_k") -> String? {
    LiveChannel.socketURL(endpoint: endpoint, apiKey: key)?.absoluteString
  }

  func testKeepsHostPortAndScheme() {
    XCTAssertEqual(url("http://localhost:4100"), "ws://localhost:4100/ws/live?key=ro_live_k")
    XCTAssertEqual(url("http://localhost:4100/"), "ws://localhost:4100/ws/live?key=ro_live_k")
    XCTAssertEqual(url("http://10.0.2.2:4100"), "ws://10.0.2.2:4100/ws/live?key=ro_live_k")
    XCTAssertEqual(url("https://collect.replayops.ai"), "wss://collect.replayops.ai/ws/live?key=ro_live_k")
    XCTAssertEqual(url("HTTPS://collect.replayops.ai:8443"), "wss://collect.replayops.ai:8443/ws/live?key=ro_live_k")
  }

  func testKeepsAPathPrefix() {
    XCTAssertEqual(url("https://example.com/replayops/"), "wss://example.com/replayops/ws/live?key=ro_live_k")
  }

  func testEncodesTheKey() {
    XCTAssertEqual(url("http://localhost:4100", key: "a+b&c"), "ws://localhost:4100/ws/live?key=a%2Bb%26c")
  }

  func testRefusesWhatIsNotAnHttpEndpoint() {
    XCTAssertNil(url("localhost:4100"))
    XCTAssertNil(url("ftp://example.com"))
    XCTAssertNil(url(""))
  }

  func testTheSocketsSessionHasNoRecorderInFront() {
    NetworkCapturingProtocol.hookSessionConfigurations()
    XCTAssertTrue(URLSessionConfiguration.default.protocolClasses?.contains { $0 == NetworkCapturingProtocol.self } ?? false)
    XCTAssertFalse(LiveChannel.sessionConfiguration().protocolClasses?.contains { $0 == NetworkCapturingProtocol.self } ?? false)
  }
}
#endif
