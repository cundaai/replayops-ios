import XCTest
@testable import ReplayOps

final class RemotePolicyTests: XCTestCase {
  func testMasksEverythingUntilThePanelAnswers() {
    let p = RemotePolicy()
    XCTAssertTrue(p.maskInputs(configured: false))
    XCTAssertTrue(p.maskInputs(configured: true))
  }

  func testThePanelChoiceWinsOverTheCode() {
    let off = RemotePolicy()
    off.apply(#"{"maskInputs":false,"live":true}"#.data(using: .utf8))
    XCTAssertFalse(off.maskInputs(configured: true))

    let on = RemotePolicy()
    on.apply(#"{"maskInputs":true}"#.data(using: .utf8))
    XCTAssertTrue(on.maskInputs(configured: false))
  }

  func testFallsBackToTheCodeWhenThePanelCannotBeRead() {
    let unreadable = RemotePolicy()
    unreadable.apply("not json".data(using: .utf8))
    XCTAssertFalse(unreadable.maskInputs(configured: false))
    XCTAssertTrue(unreadable.maskInputs(configured: true))

    let down = RemotePolicy()
    down.markUnavailable()
    XCTAssertFalse(down.maskInputs(configured: false))
  }
}
