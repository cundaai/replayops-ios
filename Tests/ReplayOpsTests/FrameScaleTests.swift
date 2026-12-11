import XCTest
import CoreGraphics
@testable import ReplayOps

/// The scale rule decides how a replay reads. Getting it wrong is not a crash —
/// it is a recording whose body text cannot be made out, which is only noticed
/// once a customer is already recording.
final class FrameScaleTests: XCTestCase {
  func testDefaultIsOnePixelPerPoint() {
    // The player draws a frame at the point size the event reports, so any
    // default below 1.0 is an upscale the viewer sees as blur.
    let config = ReplayOpsConfig(projectId: "p", apiKey: "k", endpoint: "https://e")
    XCTAssertEqual(config.frameScale, 1.0)
  }

  func testPhoneScreenKeepsTheConfiguredScale() {
    let scale = FrameScale.effective(
      configured: 1.0, size: CGSize(width: 402, height: 874), cap: 1_200)
    XCTAssertEqual(scale, 1.0)
  }

  func testLargeScreenIsCappedSoFramesStayAffordable() {
    // An iPad is ~4× a phone's area; without the cap every frame pays for it.
    let scale = FrameScale.effective(
      configured: 1.0, size: CGSize(width: 1_024, height: 1_366), cap: 1_200)
    XCTAssertEqual(scale, 1_200.0 / 1_366.0, accuracy: 0.0001)
    XCTAssertEqual(1_366 * scale, 1_200, accuracy: 0.5) // longest edge lands on the cap
  }

  func testCapNeverRaisesAScaleTheCustomerLowered() {
    let scale = FrameScale.effective(
      configured: 0.5, size: CGSize(width: 402, height: 874), cap: 1_200)
    XCTAssertEqual(scale, 0.5)
  }

  func testZeroCapMeansNoCap() {
    let scale = FrameScale.effective(
      configured: 1.0, size: CGSize(width: 4_000, height: 4_000), cap: 0)
    XCTAssertEqual(scale, 1.0)
  }

  func testDegenerateSizeIsNotDividedBy() {
    let scale = FrameScale.effective(configured: 1.0, size: .zero, cap: 1_200)
    XCTAssertEqual(scale, 1.0)
  }
}
