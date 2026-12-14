#if canImport(UIKit)
import SwiftUI
import UIKit
import XCTest
@testable import ReplayOps

/// 0.5.0 masking guarantees: SwiftUI text drawn as bare layers (iOS 26), the
/// SwiftUI `replayOpsMask()` modifier, and pausing touch recording.
@MainActor
final class MaskingTests: XCTestCase {
  // ── SwiftUI renderers ──

  func testSwiftUITextRendererNames() {
    // iOS 26: a layer with no view; the mangled prefix changes between builds.
    XCTAssertTrue(PrivacyRegistry.isSwiftUITextRenderer(
      "_TtC7SwiftUIP33_863CCF9D49B535DAEB1C7D61BEE53B5914CGDrawingLayer"))
    XCTAssertTrue(PrivacyRegistry.isSwiftUITextRenderer(
      "_TtC7SwiftUIP33_0000000000000000000000000000000014CGDrawingLayer"))
    // iOS 18 and earlier: a view.
    XCTAssertTrue(PrivacyRegistry.isSwiftUITextRenderer("SwiftUI.CGDrawingView"))
    // Not text: SF Symbols, plain layers, an app's own class of the same name.
    XCTAssertFalse(PrivacyRegistry.isSwiftUITextRenderer(
      "_TtC7SwiftUIP33_E19F490D25D5E0EC8A24903AF958E34115ColorShapeLayer"))
    XCTAssertFalse(PrivacyRegistry.isSwiftUITextRenderer("CALayer"))
    XCTAssertFalse(PrivacyRegistry.isSwiftUITextRenderer("MyApp.CGDrawingLayer"))
  }

  /// A layer with no view behind it, named like SwiftUI's text layer, is
  /// found under maskAllText, at its place in the window, and only then.
  func testViewlessTextLayerIsMaskedUnderMaskAllText() throws {
    let window = Self.visibleWindow()
    let host = UIView(frame: CGRect(x: 0, y: 100, width: 300, height: 400))
    window.addSubview(host)
    let textLayer = try XCTUnwrap(Self.fakeSwiftUITextLayerClass()).init()
    textLayer.frame = CGRect(x: 10, y: 20, width: 120, height: 18)
    host.layer.addSublayer(textLayer)
    // A layer nested inside a plain layer is reached too.
    let group = CALayer()
    group.frame = CGRect(x: 0, y: 200, width: 300, height: 100)
    let nested = try XCTUnwrap(Self.fakeSwiftUITextLayerClass()).init()
    nested.frame = CGRect(x: 5, y: 5, width: 50, height: 10)
    group.addSublayer(nested)
    host.layer.addSublayer(group)

    let registry = PrivacyRegistry()
    let rects = registry.maskedRects(in: window, maskInputs: true, maskAllText: true)
    XCTAssertTrue(rects.contains(CGRect(x: 10, y: 120, width: 120, height: 18)), "\(rects)")
    XCTAssertTrue(rects.contains(CGRect(x: 5, y: 305, width: 50, height: 10)), "\(rects)")

    XCTAssertTrue(registry.maskedRects(in: window, maskInputs: true, maskAllText: false).isEmpty)

    textLayer.isHidden = true
    nested.opacity = 0
    XCTAssertTrue(registry.maskedRects(in: window, maskInputs: true, maskAllText: true).isEmpty)
  }

  /// A view's own layer is the view walk's business: a marked view inside a
  /// layer-walked parent is reported once, by the view walk.
  func testViewBackedLayersAreLeftToTheViewWalk() {
    let window = Self.visibleWindow()
    let marked = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
    window.addSubview(marked)
    let registry = PrivacyRegistry()
    registry.mask(marked)
    XCTAssertEqual(registry.maskedRects(in: window, maskInputs: true, maskAllText: true), [marked.frame])
  }

  func testSwiftUIMaskModifierMarksTheOverlay() throws {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
    let controller = UIHostingController(rootView:
      VStack(spacing: 0) {
        Color.blue.frame(width: 200, height: 50).replayOpsMask()
        Color.green.frame(width: 200, height: 50)
      }
      .frame(width: 320, height: 640, alignment: .top)
    )
    window.rootViewController = controller
    window.makeKeyAndVisible()
    controller.view.frame = window.bounds
    controller.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))

    let rects = ReplayOps.privacy.maskedRects(in: window, maskInputs: true, maskAllText: false)
    let rect = try XCTUnwrap(rects.first, "the marked SwiftUI view must be masked")
    XCTAssertEqual(rects.count, 1)
    // Layout on some simulators lands a hair off (49.99999…), so compare with a tolerance.
    XCTAssertEqual(rect.size.width, 200, accuracy: 0.5)
    XCTAssertEqual(rect.size.height, 50, accuracy: 0.5)
    window.isHidden = true
  }

  // ── pausing touch recording ──

  func testPausedTouchesAreNotReported() {
    let tracker = TouchTracker()
    var seen: [InteractionKind] = []
    tracker.onTouch = { kind, _, _, _ in seen.append(kind) }
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 600))

    tracker.handle(FakeEvent(.began, at: CGPoint(x: 50, y: 50), time: 1), in: window)
    tracker.handle(FakeEvent(.ended, at: CGPoint(x: 50, y: 50), time: 1.05), in: window)
    XCTAssertEqual(seen, [.tap])

    tracker.paused = true
    tracker.handle(FakeEvent(.began, at: CGPoint(x: 80, y: 300), time: 2), in: window)
    tracker.handle(FakeEvent(.ended, at: CGPoint(x: 80, y: 300), time: 2.05), in: window)
    XCTAssertEqual(seen, [.tap], "a tap while paused must not be reported")

    // A touch that began while paused and ends after resuming is dropped too:
    // its start point is the PIN key.
    tracker.handle(FakeEvent(.began, at: CGPoint(x: 80, y: 300), time: 3), in: window)
    tracker.paused = false
    tracker.handle(FakeEvent(.ended, at: CGPoint(x: 80, y: 300), time: 3.05), in: window)
    XCTAssertEqual(seen, [.tap])

    // And one that began before pausing and ends while paused.
    tracker.handle(FakeEvent(.began, at: CGPoint(x: 10, y: 10), time: 4), in: window)
    tracker.paused = true
    tracker.handle(FakeEvent(.ended, at: CGPoint(x: 10, y: 10), time: 4.05), in: window)
    XCTAssertEqual(seen, [.tap])

    tracker.paused = false
    tracker.handle(FakeEvent(.began, at: CGPoint(x: 50, y: 50), time: 5), in: window)
    tracker.handle(FakeEvent(.ended, at: CGPoint(x: 50, y: 50), time: 5.05), in: window)
    XCTAssertEqual(seen, [.tap, .tap])
  }

  func testPublicPauseApi() {
    XCTAssertFalse(ReplayOps.isTouchTrackingPaused)
    ReplayOps.pauseTouchTracking()
    XCTAssertTrue(ReplayOps.isTouchTrackingPaused)
    XCTAssertTrue(TouchTracker.shared.paused)
    ReplayOps.resumeTouchTracking()
    XCTAssertFalse(ReplayOps.isTouchTrackingPaused)
  }

  // ── helpers ──

  /// A new window is hidden, and the walk skips hidden views.
  private static func visibleWindow() -> UIWindow {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
    window.isHidden = false
    return window
  }

  /// A CALayer subclass registered at runtime under SwiftUI's iOS 26 text
  /// layer name, so the walk meets the same class name it meets in an app.
  private static func fakeSwiftUITextLayerClass() -> CALayer.Type? {
    let name = "_TtC7SwiftUIP33_FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF14CGDrawingLayer"
    if let existing = NSClassFromString(name) as? CALayer.Type { return existing }
    guard let made = objc_allocateClassPair(CALayer.self, name, 0) else { return nil }
    objc_registerClassPair(made)
    return made as? CALayer.Type
  }
}

private final class FakeTouch: UITouch {
  let point: CGPoint
  let fakePhase: UITouch.Phase
  let time: TimeInterval
  init(_ phase: UITouch.Phase, at point: CGPoint, time: TimeInterval) {
    self.point = point; fakePhase = phase; self.time = time
    super.init()
  }
  override func location(in view: UIView?) -> CGPoint { point }
  override var phase: UITouch.Phase { fakePhase }
  override var timestamp: TimeInterval { time }
  override var tapCount: Int { 1 }
  override var view: UIView? { nil }
}

private final class FakeEvent: UIEvent {
  let touch: FakeTouch
  init(_ phase: UITouch.Phase, at point: CGPoint, time: TimeInterval) {
    touch = FakeTouch(phase, at: point, time: time)
    super.init()
  }
  override var type: UIEvent.EventType { .touches }
  override var allTouches: Set<UITouch>? { [touch] }
}
#endif
