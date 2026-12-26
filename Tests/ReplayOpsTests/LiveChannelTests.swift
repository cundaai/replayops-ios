#if canImport(UIKit)
import XCTest
@testable import ReplayOps

/// The Live socket's address and session: the collector's host, port and path
/// prefix survive, and the network recorder never sits in front of the socket.
final class LiveChannelTests: XCTestCase {
  private func url(_ endpoint: String, key: String = "ro_live_k") -> String? {
    LiveChannel.socketURL(endpoint: endpoint, apiKey: key)?.absoluteString
  }

  func testAnUnchangedScreenIsSentAgainOnlyToSomeoneWatching() {
    XCTAssertFalse(SessionRecorder.resendDue(watching: false, sinceLastMs: 60_000, everyMs: 5_000))
    XCTAssertFalse(SessionRecorder.resendDue(watching: true, sinceLastMs: 4_999, everyMs: 5_000))
    XCTAssertTrue(SessionRecorder.resendDue(watching: true, sinceLastMs: 5_000, everyMs: 5_000))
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

  func testHandsTheOperatorsChatToTheAppOnTheMainThread() {
    let channel = LiveChannel(config: ReplayOpsConfig(projectId: "p", apiKey: "k", endpoint: "http://localhost:4100"),
                              sessionId: "s", identity: { [:] }, meta: { [:] })
    let got = expectation(description: "chat")
    channel.onChat = { text in
      XCTAssertTrue(Thread.isMainThread)
      XCTAssertEqual(text, "Hi, I can see the cart. Tap Pay once more?")
      got.fulfill()
    }
    channel.handleForTest(#"{"t":"chat","text":"Hi, I can see the cart. Tap Pay once more?"}"#)
    channel.handleForTest(#"{"t":"chat","text":""}"#) // empty: ignored
    channel.handleForTest(#"{"t":"control-cmd","cmd":{}}"#) // remote control: ignored on a phone
    wait(for: [got], timeout: 2)
  }

  @MainActor
  func testTheChatPanelKeepsTheLatestLines() {
    let panel = LiveChatPanel()
    for n in 0..<10 { panel.append(fromOperator: n % 2 == 0, "line \(n)") }
    XCTAssertEqual(panel.lines.count, LiveChatPanel.maxLines)
    XCTAssertEqual(panel.lines.last?.text, "line 9")
    XCTAssertEqual(panel.lines.last?.fromOperator, false)
  }
}
#endif
