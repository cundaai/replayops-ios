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
  func testReactNativeTextIsText() {
    XCTAssertTrue(PrivacyRegistry.isReactText("RCTParagraphComponentView"))
    XCTAssertTrue(PrivacyRegistry.isReactText("RCTTextView"))
    XCTAssertFalse(PrivacyRegistry.isReactText("RCTViewComponentView"))
  }

  /// The new architecture's views carry `nativeId`; the category's `nativeID`
  /// is there as well, and empty.
  func testAReactNativeIdIsFoundUnderEitherName() {
    final class Fabric: UIView {
      @objc var nativeId: String? = "replayops-mask-r1"
      @objc var nativeID: String?
    }
    final class Paper: UIView { @objc var nativeID: String? = "replayops-mask-r2" }
    XCTAssertEqual(PrivacyRegistry.reactNativeId(Fabric()), "replayops-mask-r1")
    XCTAssertEqual(PrivacyRegistry.reactNativeId(Paper()), "replayops-mask-r2")
    XCTAssertNil(PrivacyRegistry.reactNativeId(UIView()))
  }

  func testViewBackedLayersAreLeftToTheViewWalk() {
    let window = Self.visibleWindow()
    let marked = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
    window.addSubview(marked)
    let registry = PrivacyRegistry()
    registry.mask(marked)
    XCTAssertEqual(registry.maskedRects(in: window, maskInputs: true, maskAllText: true), [marked.frame])
  }

  // ── masks while the screen moves (0.6.1) ──

  /// A field sliding away is drawn where the animation has it, not where the
  /// model already is. Both places must be covered, and the frame held back.
  func testMovingFieldIsMaskedWhereItIsDrawn() throws {
    let window = Self.visibleWindow()
    let field = UITextField(frame: CGRect(x: 10, y: 100, width: 200, height: 40))
    window.addSubview(field)
    CATransaction.flush()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    XCTAssertFalse(PrivacyRegistry().regions(in: window, maskInputs: true, maskAllText: false).moving)

    UIView.animate(withDuration: 2, delay: 0, options: .curveLinear) { field.frame.origin.x = 1000 }
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    let regions = PrivacyRegistry().regions(in: window, maskInputs: true, maskAllText: false)
    XCTAssertTrue(regions.moving)
    let shown = try XCTUnwrap(field.layer.presentation()).frame
    XCTAssertLessThan(shown.minX, 900)
    XCTAssertTrue(regions.rects.contains { $0.contains(shown.insetBy(dx: 1, dy: 1)) }, "\(regions.rects) \(shown)")
  }

  func testFadingFieldStaysMaskedUntilItIsGone() {
    let window = Self.visibleWindow()
    let field = UITextField(frame: CGRect(x: 10, y: 100, width: 200, height: 40))
    window.addSubview(field)
    CATransaction.flush()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    UIView.animate(withDuration: 2) { field.alpha = 0 }
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    XCTAssertFalse(PrivacyRegistry().maskedRects(in: window, maskInputs: true, maskAllText: false).isEmpty)
  }

  /// A cross-dissolve shows the old screen as pixels: covered whole.
  func testOldScreenInACrossDissolveIsCovered() {
    let window = Self.visibleWindow()
    let host = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
    window.addSubview(host)
    let transition = CATransition()
    transition.duration = 5
    host.layer.add(transition, forKey: kCATransition)
    let regions = PrivacyRegistry().regions(in: window, maskInputs: true, maskAllText: false)
    XCTAssertTrue(regions.moving)
    XCTAssertTrue(regions.rects.contains { $0.contains(host.frame) })
  }

  func testMasksCoverTheDistanceMovedWhileDrawing() {
    let a = CGRect(x: 100, y: 50, width: 80, height: 20)
    XCTAssertEqual(FrameCapturer.swept([a], [a]), [a])
    XCTAssertEqual(FrameCapturer.swept([a], [a.offsetBy(dx: 10, dy: 0)]), [CGRect(x: 90, y: 50, width: 110, height: 20)])
    XCTAssertEqual(FrameCapturer.swept([a], []).count, 1)
  }

  /// An alert in a window of its own lies over the app's: the field under it is
  /// part of the picture, and is covered in it.
  @MainActor
  func testAWindowUnderTheKeyWindowIsCapturedAndMasked() throws {
    let app = Self.visibleWindow()
    let field = UITextField(frame: CGRect(x: 10, y: 100, width: 200, height: 40))
    app.addSubview(field)
    guard let scene = app.windowScene else { throw XCTSkip("no scene in this test host") }
    let alert = UIWindow(windowScene: scene)
    alert.windowLevel = .alert
    alert.isHidden = false
    defer { alert.isHidden = true }
    let windows = FrameCapturer.windows(upTo: alert)
    XCTAssertTrue(windows.last === alert)
    XCTAssertTrue(windows.dropLast().contains { $0 === app })
    let capturer = FrameCapturer(config: ReplayOpsConfig(projectId: "p", apiKey: "k", endpoint: "http://localhost"), privacy: PrivacyRegistry())
    let rects = capturer.regions(in: windows).rects
    XCTAssertTrue(rects.contains(field.frame), "\(rects)")
  }

  /// The pixels can be a refresh older than the view tree: a view that jumped
  /// is still drawn where it was, one that left as well.
  func testAViewThatMovedOrLeftIsCoveredWhereItWas() {
    let moved = CALayer(), left = CALayer(), still = CALayer()
    let a = CGRect(x: 10, y: 100, width: 80, height: 20), b = CGRect(x: 10, y: 200, width: 80, height: 20)
    let was = PrivacyRegistry.Regions(rects: [a, b, a], layers: [moved, left, still])
    let now = PrivacyRegistry.Regions(rects: [a.offsetBy(dx: 0, dy: 40), a], layers: [moved, still])
    XCTAssertEqual(FrameCapturer.earlier(was, now), [CGRect(x: 10, y: 100, width: 80, height: 60), b])
    XCTAssertEqual(FrameCapturer.earlier(nil, now), [])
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

  // ── what a tap is called ──

  func testATapIsNamedByTheControlAroundIt() throws {
    let window = Self.visibleWindow()
    let button = UIButton(type: .system)
    button.frame = CGRect(x: 0, y: 0, width: 200, height: 50)
    button.setTitle("Pay now", for: .normal)
    let icon = UIImageView(frame: CGRect(x: 10, y: 10, width: 20, height: 20))
    button.addSubview(icon)
    window.addSubview(button)
    let at = CGPoint(x: 15, y: 15)
    XCTAssertEqual(TouchTracker.describe(icon, at: at, in: window, maskAllText: false), "Pay now")
    XCTAssertEqual(TouchTracker.describe(icon, at: at, in: window, maskAllText: true), "UIButton")
    ReplayOps.setName("Checkout", for: button)
    XCTAssertEqual(TouchTracker.describe(icon, at: at, in: window, maskAllText: true), "Checkout")
    ReplayOps.setName(nil, for: button)
    button.accessibilityIdentifier = "pay"
    XCTAssertEqual(TouchTracker.describe(icon, at: at, in: window, maskAllText: false), "pay")
  }

  func testTypedTextIsNeverATapName() {
    let window = Self.visibleWindow()
    let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
    field.text = "4242 4242 4242 4242"
    window.addSubview(field)
    XCTAssertEqual(TouchTracker.describe(field, at: CGPoint(x: 5, y: 5), in: window, maskAllText: false), "UITextField")
  }

  /// 0.6.1 sent the text under a mask as the tap's name.
  func testNothingUnderAMaskIsATapName() {
    let window = Self.visibleWindow()
    let card = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
    let button = UIButton(type: .system)
    button.frame = CGRect(x: 0, y: 0, width: 200, height: 50)
    button.setTitle("TR99 0001", for: .normal)
    let label = UILabel(frame: CGRect(x: 0, y: 60, width: 200, height: 30))
    label.text = "TR99 0002"
    label.accessibilityLabel = "TR99 0002"
    card.addSubview(button)
    card.addSubview(label)
    window.addSubview(card)
    ReplayOps.mask(card)
    defer { ReplayOps.unmask(card) }
    XCTAssertEqual(TouchTracker.describe(button, at: CGPoint(x: 5, y: 5), in: window, maskAllText: false), "UIButton")
    XCTAssertEqual(TouchTracker.describe(label, at: CGPoint(x: 5, y: 65), in: window, maskAllText: false), "UILabel")
    button.accessibilityIdentifier = "copy-iban"
    XCTAssertEqual(TouchTracker.describe(button, at: CGPoint(x: 5, y: 5), in: window, maskAllText: false), "copy-iban")
  }

  /// React Native joins the texts inside a control into its label.
  func testALabelMadeOfPrivateTextIsNoTapName() {
    let window = Self.visibleWindow()
    let row = UIControl(frame: CGRect(x: 0, y: 0, width: 300, height: 60))
    row.accessibilityLabel = "Balance 12,400"
    let shown = UILabel(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
    shown.text = "Balance"
    let hidden = UILabel(frame: CGRect(x: 100, y: 0, width: 100, height: 30))
    hidden.text = "12,400"
    row.addSubview(shown)
    row.addSubview(hidden)
    window.addSubview(row)
    XCTAssertEqual(TouchTracker.describe(row, at: CGPoint(x: 5, y: 40), in: window, maskAllText: false), "Balance 12,400")
    ReplayOps.mask(hidden)
    defer { ReplayOps.unmask(hidden) }
    XCTAssertEqual(TouchTracker.describe(row, at: CGPoint(x: 5, y: 40), in: window, maskAllText: false), "Balance")
  }

  func testAMaskOverTheContentHidesItsNameToo() {
    let window = Self.visibleWindow()
    let button = UIButton(type: .system)
    button.frame = CGRect(x: 0, y: 0, width: 200, height: 50)
    button.setTitle("TR99 0003", for: .normal)
    let marker = UIView(frame: button.frame)
    window.addSubview(marker)
    window.addSubview(button)
    ReplayOps.mask(marker)
    defer { ReplayOps.unmask(marker) }
    XCTAssertEqual(TouchTracker.describe(button, at: CGPoint(x: 5, y: 5), in: window, maskAllText: false), "UIButton")
  }

  // ── the keyboard ──

  /// Where a key was pressed spells what was typed.
  func testKeysAreNotTouches() throws {
    let tracker = TouchTracker()
    var seen = 0
    tracker.onTouch = { _, _, _, _ in seen += 1 }
    let app = Self.visibleWindow()
    let keys = Self.window(ofClass: "UIRemoteKeyboardWindow_ReplayOpsTest")
    tracker.handle(FakeEvent(.began, at: CGPoint(x: 83, y: 671), time: 1), in: keys)
    tracker.handle(FakeEvent(.ended, at: CGPoint(x: 83, y: 671), time: 1.05), in: keys)
    XCTAssertEqual(seen, 0)
    // Down on a key, up over the app: still a key.
    tracker.handle(FakeEvent(.began, at: CGPoint(x: 83, y: 671), time: 2), in: keys)
    tracker.handle(FakeEvent(.ended, at: CGPoint(x: 83, y: 400), time: 2.05), in: app)
    XCTAssertEqual(seen, 0)
    tracker.handle(FakeEvent(.began, at: CGPoint(x: 10, y: 10), time: 3), in: app)
    tracker.handle(FakeEvent(.ended, at: CGPoint(x: 10, y: 10), time: 3.05), in: app)
    XCTAssertEqual(seen, 1)
  }

  func testAKeyInsideTheAppsOwnWindowIsKnownByItsView() throws {
    let window = Self.visibleWindow()
    let board = try XCTUnwrap(Self.viewClass("UIKeyboardLayoutStar_ReplayOpsTest")).init(frame: CGRect(x: 0, y: 400, width: 300, height: 200))
    let key = UIView(frame: CGRect(x: 0, y: 0, width: 30, height: 40))
    board.addSubview(key)
    window.addSubview(board)
    XCTAssertTrue(TouchTracker.isOnKeyboard(key, in: window))
    XCTAssertFalse(TouchTracker.isOnKeyboard(UIView(), in: window))
  }

  func testATabIsNamedByItsTitle() throws {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    let tabs = UITabBarController()
    tabs.viewControllers = ["Home", "Cart"].map { t in
      let c = UIViewController(); c.tabBarItem = UITabBarItem(title: t, image: nil, tag: 0); return c
    }
    window.rootViewController = tabs
    window.makeKeyAndVisible()
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    var seen = Set<String>()
    let bar = tabs.tabBar.convert(tabs.tabBar.bounds, to: window)
    for x in stride(from: bar.minX + 5, to: bar.maxX, by: 10) {
      let at = CGPoint(x: x, y: bar.minY + 25)
      if let name = TouchTracker.describe(window.hitTest(at, with: nil), at: at, in: window, maskAllText: false) { seen.insert(name) }
    }
    XCTAssertTrue(seen.contains("Home") && seen.contains("Cart"), "\(seen)")
    window.isHidden = true
  }

  func testSwiftUINameModifier() {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
    let controller = UIHostingController(rootView: Button("x") {}.frame(width: 320, height: 640).replayOpsName("Pay"))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let at = CGPoint(x: 160, y: 320)
    XCTAssertEqual(TouchTracker.describe(window.hitTest(at, with: nil), at: at, in: window, maskAllText: true), "Pay")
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

  private static func viewClass(_ name: String, of parent: UIView.Type = UIView.self) -> UIView.Type? {
    if let existing = NSClassFromString(name) as? UIView.Type { return existing }
    guard let made = objc_allocateClassPair(parent, name, 0) else { return nil }
    objc_registerClassPair(made)
    return made as? UIView.Type
  }

  private static func window(ofClass name: String) -> UIWindow {
    let type = viewClass(name, of: UIWindow.self) as! UIWindow.Type
    return type.init(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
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
