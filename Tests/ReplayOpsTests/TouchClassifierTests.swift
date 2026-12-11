import XCTest
@testable import ReplayOps

/// The rule that turns finger geometry into something a reviewer sees on the
/// timeline. Worth pinning down: a scroll misread as a tap becomes a phantom
/// "click" — and three of those would fabricate a rage-click.
final class TouchClassifierTests: XCTestCase {
  func testShortQuickTouchIsATap() {
    XCTAssertEqual(TouchClassifier.classify(dx: 2, dy: 3, duration: 0.08, tapCount: 1), .tap)
  }

  func testWobbleWithinThresholdIsStillATap() {
    // A finger never lands perfectly still; 11pt of drift must not become a scroll.
    XCTAssertEqual(TouchClassifier.classify(dx: 7, dy: 8, duration: 0.1, tapCount: 1), .tap)
  }

  func testSecondTapIsADoubleTap() {
    XCTAssertEqual(TouchClassifier.classify(dx: 0, dy: 0, duration: 0.1, tapCount: 2), .doubleTap)
  }

  func testHeldInPlaceIsALongPress() {
    XCTAssertEqual(TouchClassifier.classify(dx: 1, dy: 1, duration: 0.9, tapCount: 1), .longPress)
  }

  func testVerticalDragIsAScroll() {
    XCTAssertEqual(TouchClassifier.classify(dx: 4, dy: -160, duration: 0.3, tapCount: 1), .scroll)
  }

  func testHorizontalDragIsASwipe() {
    XCTAssertEqual(TouchClassifier.classify(dx: 200, dy: 10, duration: 0.3, tapCount: 1), .swipe)
  }

  func testALongHoldThatMovesIsStillADrag() {
    // Drag-to-reorder: held for a second, then moved. The movement is the point.
    XCTAssertEqual(TouchClassifier.classify(dx: 0, dy: 120, duration: 1.4, tapCount: 1), .scroll)
  }
}

/// Screens travel as URLs so the server needs no mobile special case — that
/// only holds if the encoding survives the names apps really use.
final class ScreenURLTests: XCTestCase {
  func testScreenBecomesAnAppURL() {
    XCTAssertEqual(EventBatch.screenURL("CheckoutScreen"), "app://CheckoutScreen")
  }

  func testSpacesAndSlashesAreEncoded() {
    XCTAssertEqual(EventBatch.screenURL("Order Detail"), "app://Order%20Detail")
  }
}
