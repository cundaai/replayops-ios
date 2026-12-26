#if canImport(UIKit)
import XCTest
@testable import ReplayOps

/// The Objective-C face: the names an Objective-C app types exist in the
/// runtime, and a config built there reaches the SDK unchanged.
final class ObjCTests: XCTestCase {
  func testObjectiveCNamesExist() throws {
    let sdk: AnyClass = try XCTUnwrap(NSClassFromString("ROReplayOps"))
    let meta: AnyClass = try XCTUnwrap(object_getClass(sdk))
    for name in ["startWithConfig:", "stop", "optIn", "optOut", "isOptedOut", "identify:traits:",
                 "track:properties:", "log:level:", "setScreen:", "mask:", "unmask:", "instrument:",
                 "captureError:message:", "captureErrorWithMessage:stack:", "noteFatalErrorWithMessage:stack:", "sessionId", "sdkVersion",
                 "pauseTouchTracking", "resumeTouchTracking", "isTouchTrackingPaused"] {
      XCTAssertTrue(class_respondsToSelector(meta, NSSelectorFromString(name)), name)
    }
    let config: AnyClass = try XCTUnwrap(NSClassFromString("ROConfig"))
    XCTAssertTrue(class_respondsToSelector(config, NSSelectorFromString("initWithProjectId:apiKey:endpoint:")))
    XCTAssertTrue(class_respondsToSelector(config, NSSelectorFromString("setMaskAllText:")))
  }

  func testDefaultsMatchTheSwiftConfig() {
    let objc = ReplayOpsObjCConfig(projectId: "p", apiKey: "k", endpoint: "https://e")
    let swift = ReplayOpsConfig(projectId: "p", apiKey: "k", endpoint: "https://e")
    let made = objc.swiftConfig
    XCTAssertEqual(made.samplingRate, swift.samplingRate)
    XCTAssertEqual(made.minFrameIntervalMs, swift.minFrameIntervalMs)
    XCTAssertEqual(made.maskInputs, swift.maskInputs)
    XCTAssertEqual(made.maskAllText, swift.maskAllText)
    XCTAssertEqual(made.live, swift.live)
    XCTAssertEqual(made.appHangThresholdMs, swift.appHangThresholdMs)
    XCTAssertEqual(made.autoScreenNames, swift.autoScreenNames)
  }

  func testChangesReachTheSwiftConfig() {
    let objc = ReplayOpsObjCConfig(projectId: "p", apiKey: "k", endpoint: "https://e")
    objc.maskAllText = true
    objc.samplingRate = 0.25
    objc.environment = "staging"
    objc.live = false
    objc.autoScreenNames = false
    let made = objc.swiftConfig
    XCTAssertTrue(made.maskAllText)
    XCTAssertEqual(made.samplingRate, 0.25)
    XCTAssertEqual(made.environment, "staging")
    XCTAssertFalse(made.live)
    XCTAssertFalse(made.autoScreenNames)
    XCTAssertEqual(made.endpoint, "https://e")
  }
}
#endif
