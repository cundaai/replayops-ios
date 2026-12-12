#if canImport(UIKit)
import UIKit

/// Observes touches without the host app wiring anything up.
///
/// `UIWindow.sendEvent` is the single funnel every touch passes through, so
/// swizzling it once sees taps, drags and scrolls across the whole app —
/// including UIKit controls, SwiftUI (which renders into UIKit) and any
/// third-party view. Gesture recognisers would only see what they are attached
/// to.
final class TouchTracker {
  static let shared = TouchTracker()
  /// Set by the recorder; nil while recording is stopped.
  var onTouch: ((InteractionKind, CGPoint, CGPoint?, String?) -> Void)?

  private var began: (point: CGPoint, time: TimeInterval)?
  private static var installed = false

  /// `ReplayOps.pauseTouchTracking()`: while set, no touch is recorded at all
  /// (not its position, its kind or what it hit). Global, so a PIN screen
  /// that pauses before a recording starts stays paused when it does.
  var paused: Bool {
    get { pauseLock.lock(); defer { pauseLock.unlock() }; return isPaused }
    set { pauseLock.lock(); isPaused = newValue; pauseLock.unlock() }
  }
  private var isPaused = false
  private let pauseLock = NSLock()

  static func install() {
    guard !installed else { return }
    installed = true
    let original = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:)))
    let replacement = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.ro_sendEvent(_:)))
    if let original, let replacement { method_exchangeImplementations(original, replacement) }
  }

  func handle(_ event: UIEvent, in window: UIWindow) {
    guard event.type == .touches, let touch = event.allTouches?.first else { return }
    // A touch that began or ends while paused is dropped whole: half of a
    // gesture still says where the finger was.
    if paused { began = nil; return }
    let point = touch.location(in: window)
    switch touch.phase {
    case .began:
      began = (point, touch.timestamp)
    case .ended, .cancelled:
      defer { began = nil }
      guard let start = began else { return }
      let kind = TouchClassifier.classify(
        dx: Double(point.x - start.point.x),
        dy: Double(point.y - start.point.y),
        duration: touch.timestamp - start.time,
        tapCount: touch.tapCount
      )
      let target = Self.describe(touch.view)
      // Only a drag has somewhere to draw a line to.
      let movedTo = (kind == .scroll || kind == .swipe) ? point : nil
      onTouch?(kind, kind == .tap || kind == .doubleTap || kind == .longPress ? point : start.point, movedTo, target)
    default:
      break
    }
  }

  /// What was touched — the accessibility identifier if the app set one, else
  /// the class name. This is the native stand-in for a DOM selector: it is what
  /// tells a dead tap (nothing happened) from a live one.
  private static func describe(_ view: UIView?) -> String? {
    guard let view else { return nil }
    if let id = view.accessibilityIdentifier, !id.isEmpty { return id }
    if let label = view.accessibilityLabel, !label.isEmpty { return label }
    return String(describing: type(of: view))
  }
}

extension UIWindow {
  @objc fileprivate func ro_sendEvent(_ event: UIEvent) {
    TouchTracker.shared.handle(event, in: self)
    // Swizzled: this call now reaches the original implementation.
    ro_sendEvent(event)
  }
}

/// Reports screen changes, which become the session's `app://` journey — the
/// native equivalent of a page view.
final class ScreenTracker {
  static let shared = ScreenTracker()
  var onScreen: ((String) -> Void)?
  /// A screen of the app was popped or dismissed: the user went back.
  var onBack: (() -> Void)?
  private(set) var current = "Launch"
  private static var installed = false

  static func install() {
    guard !installed else { return }
    installed = true
    swap(#selector(UIViewController.viewDidAppear(_:)), #selector(UIViewController.ro_viewDidAppear(_:)))
    swap(#selector(UIViewController.viewWillDisappear(_:)), #selector(UIViewController.ro_viewWillDisappear(_:)))
  }

  private static func swap(_ a: Selector, _ b: Selector) {
    let original = class_getInstanceMethod(UIViewController.self, a)
    let replacement = class_getInstanceMethod(UIViewController.self, b)
    if let original, let replacement { method_exchangeImplementations(original, replacement) }
  }

  /// Leaving a screen backwards: popped off a navigation stack (the back
  /// button or the edge swipe) or dismissed. UIKit's own containers are skipped.
  func leaving(_ controller: UIViewController) {
    guard controller.isMovingFromParent || controller.isBeingDismissed else { return }
    let raw = String(describing: type(of: controller))
    if raw.hasPrefix("UI") && !raw.contains("<") { return }
    onBack?()
  }

  func report(_ controller: UIViewController) {
    let name = Self.name(of: controller)
    guard name != current else { return }
    current = name
    onScreen?(name)
  }

  /// Skips UIKit's own containers so the journey reads as the app's screens,
  /// not the navigation plumbing around them.
  private static func name(of controller: UIViewController) -> String {
    let raw = String(describing: type(of: controller))
    if raw.hasPrefix("UI") || raw.hasPrefix("_") {
      // A hosting controller is SwiftUI's wrapper; its generic parameter is the
      // actual view, which is the name a developer would recognise.
      if let inner = raw.split(separator: "<").dropFirst().first {
        return String(inner).replacingOccurrences(of: ">", with: "")
      }
    }
    return raw
  }
}

extension UIViewController {
  @objc fileprivate func ro_viewDidAppear(_ animated: Bool) {
    ro_viewDidAppear(animated)
    ScreenTracker.shared.report(self)
  }

  @objc fileprivate func ro_viewWillDisappear(_ animated: Bool) {
    ro_viewWillDisappear(animated)
    ScreenTracker.shared.leaving(self)
  }
}

#endif
