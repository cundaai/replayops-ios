import XCTest
@testable import ReplayOps

final class UploadTroubleTests: XCTestCase {
  private let host = "http://collector.test"

  func testNamesTheReason() {
    let plain = UploadTrouble.of(
      endpoint: host, status: 0, error: URLError(.appTransportSecurityRequiresSecureConnection), answer: nil)
    XCTAssertEqual(plain?.kind, .plainHTTP)
    XCTAssertTrue(plain!.message.contains("NSAppTransportSecurity"))
    let refused = UploadTrouble.of(endpoint: host, status: 401, error: nil, answer: Data("Invalid API key".utf8))
    XCTAssertEqual(refused?.message, "http://collector.test answered 401: Invalid API key")
    XCTAssertEqual(UploadTrouble.of(endpoint: host, status: 0, error: URLError(.timedOut), answer: nil)?.kind, .network)
    XCTAssertNil(UploadTrouble.of(endpoint: host, status: 202, error: nil, answer: nil))
    XCTAssertNil(UploadTrouble.of(endpoint: host, status: 0, error: URLError(.cancelled), answer: nil))
  }

  func testSaysEachKindOnce() {
    var said: [String] = []
    let troubles = UploadTroubles { said.append($0) }
    let refused = UploadTrouble(kind: .rejected, message: "401")
    troubles.report(refused)
    troubles.report(refused)
    troubles.report(UploadTrouble(kind: .network, message: "offline"))
    XCTAssertEqual(said, ["upload failed: 401", "upload failed: offline"])
  }
}
