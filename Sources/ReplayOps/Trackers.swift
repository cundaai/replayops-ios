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

  /// With `maskAllText` a button's title is not sent as the tap's name either.
  var maskAllText = false

  private var began: (point: CGPoint, time: TimeInterval, target: String?)?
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

  @MainActor
  func handle(_ event: UIEvent, in window: UIWindow) {
    guard event.type == .touches, let touch = event.allTouches?.first else { return }
    // A touch that began or ends while paused is dropped whole: half of a
    // gesture still says where the finger was.
    if paused { began = nil; return }
    // The keyboard's keys: where they were pressed spells what was typed, in a
    // password field as well. The windows it lives in also hold an app's own
    // `inputView` (a PIN pad) and `inputAccessoryView`.
    if Self.isOnKeyboard(touch.view, in: touch.window ?? window) { began = nil; return }
    let point = touch.location(in: window)
    switch touch.phase {
    case .began:
      // Named at the start: a tap that opens a screen or rebuilds a SwiftUI view
      // has lost its view by the time it ends.
      began = (point, touch.timestamp, Self.describe(touch.view ?? window.hitTest(point, with: nil), at: point, in: window, maskAllText: maskAllText))
    case .ended, .cancelled:
      defer { began = nil }
      guard let start = began else { return }
      let kind = TouchClassifier.classify(
        dx: Double(point.x - start.point.x),
        dy: Double(point.y - start.point.y),
        duration: touch.timestamp - start.time,
        tapCount: touch.tapCount
      )
      let target = start.target
      // Only a drag has somewhere to draw a line to.
      let movedTo = (kind == .scroll || kind == .swipe) ? point : nil
      onTouch?(kind, kind == .tap || kind == .doubleTap || kind == .longPress ? point : start.point, movedTo, target)
    default:
      break
    }
  }

  static func isOnKeyboard(_ view: UIView?, in window: UIWindow) -> Bool {
    if FrameCapturer.isKeyboard(window) { return true }
    var next = view
    while let v = next {
      let name = NSStringFromClass(type(of: v))
      if name.hasPrefix("UIKeyboard") || name.hasPrefix("_UIKeyboard") || name.hasPrefix("UIKB") || name.hasPrefix("UIInputSet") || name.hasPrefix("TUI") { return true }
      next = v.superview
    }
    return false
  }

  /// What was touched, the native stand-in for a DOM selector: the name the app
  /// gave it, an accessibility identifier, the title of the button around the
  /// point, else the class name. The view under a finger is often a button's
  /// inner image or a SwiftUI host, so the walk goes up to the control.
  @MainActor
  static func describe(_ view: UIView?, at point: CGPoint, in window: UIWindow, maskAllText: Bool) -> String? {
    if let name = ReplayOps.names.name(at: point, in: window) { return name }
    guard let view else { return nil }
    // Under or in anything private, only what the app's developer named it.
    let readable = !maskAllText && !ReplayOps.privacy.hides(view, at: point, in: window)
    var next: UIView? = view
    for _ in 0..<8 {
      guard let v = next, v !== window else { break }
      if let id = v.accessibilityIdentifier, !id.isEmpty { return id }
      if isControl(v) {
        if readable, let title = title(of: v) { return title }
        return String(describing: type(of: v))
      }
      next = v.superview
    }
    if readable, !isTyped(view), !ReplayOps.privacy.holdsPrivate(view), let label = view.accessibilityLabel, !label.isEmpty { return String(label.prefix(80)) }
    return String(describing: type(of: view))
  }

  /// UIKit's tab and bar buttons are private views, not always UIControls.
  private static func isControl(_ v: UIView) -> Bool {
    if v is UIControl || v.accessibilityTraits.contains(.button) { return true }
    let cls = String(describing: type(of: v))
    return cls.hasSuffix("TabButton") || cls.hasSuffix("BarButton")
  }

  private static func isTyped(_ v: UIView) -> Bool { v is UITextField || v is UITextView }

  @MainActor
  private static func title(of control: UIView) -> String? {
    // What somebody typed is never a name, and neither is a view marked private.
    if isTyped(control) || ReplayOps.privacy.isMarked(control) { return nil }
    // React Native puts a control's label together from the texts inside it, the
    // private ones too, so a label counts only when nothing in there is private.
    if !ReplayOps.privacy.holdsPrivate(control), let label = control.accessibilityLabel, !label.isEmpty { return String(label.prefix(80)) }
    if let button = control as? UIButton, let title = button.currentTitle, !title.isEmpty,
       button.titleLabel.map({ !ReplayOps.privacy.isMarked($0) }) ?? true { return String(title.prefix(80)) }
    var queue = control.subviews
    while !queue.isEmpty {
      let v = queue.removeFirst()
      if ReplayOps.privacy.isMarked(v) || v.isHidden { continue }
      if let text = (v as? UILabel)?.text, !text.isEmpty { return String(text.prefix(80)) }
      queue.append(contentsOf: v.subviews)
    }
    return nil
  }
}

/// Names the app gave its views: `ReplayOps.setName(_:for:)`, `.replayOpsName(_:)`.
final class NameRegistry {
  private let names = NSMapTable<UIView, NSString>.weakToStrongObjects()

  @MainActor
  func set(_ name: String?, for view: UIView) {
    if let name, !name.isEmpty { names.setObject(name as NSString, forKey: view) } else { names.removeObject(forKey: view) }
  }

  /// The smallest named view under the point: a named button inside a named card.
  @MainActor
  func name(at point: CGPoint, in window: UIWindow) -> String? {
    var best: (area: CGFloat, name: String)?
    for case let view as UIView in names.keyEnumerator().allObjects where view.window === window && !view.isHidden {
      let rect = view.convert(view.bounds, to: window)
      let area = rect.width * rect.height
      guard rect.contains(point), area < best?.area ?? .infinity, let name = names.object(forKey: view) else { continue }
      best = (area, name as String)
    }
    return best?.name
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
    // Out of a container that is no navigation stack is not a step back: MAUI's
    // Shell takes a page out of one when it goes forward.
    guard (controller.isMovingFromParent && controller.parent is UINavigationController) || controller.isBeingDismissed else { return }
    if Self.isNoStepBack(controller) { return }
    onBack?()
  }

  /// UIKit's own containers, an answered alert (React Native has a class of its
  /// own for it) and the system's sheets.
  static func isNoStepBack(_ controller: UIViewController) -> Bool {
    let raw = String(describing: type(of: controller))
    return ((raw.hasPrefix("UI") || raw.hasPrefix("_")) && !raw.contains("<")) || controller is UIAlertController || raw == "RCTAlertController" || isSystemSheet(controller)
  }

  /// A sheet of the system over the app ("Save Password?"), drawn by another
  /// process. The screen under it does not appear again when it closes, so its
  /// name would stay.
  static func isSystemSheet(_ controller: UIViewController) -> Bool {
    let type = type(of: controller)
    return NSStringFromClass(type).hasSuffix("RemoteViewController") || Bundle(for: type).bundlePath.contains("/PrivateFrameworks/")
  }

  /// The screen in front, and the names the app gave to screens: a name given
  /// with `setScreen` stays with its screen, so closing a sheet or coming back
  /// to it does not replace that name with a class name.
  private weak var front: UIViewController?
  private let given = NSMapTable<UIViewController, NSString>.weakToStrongObjects()

  func report(_ controller: UIViewController) {
    guard let name = given.object(forKey: controller) as String? ?? Self.name(of: controller) else { return }
    front = controller
    current = name
    onScreen?(name)
  }

  /// The app named the screen in front itself.
  func named(_ name: String) {
    current = name
    if let front { given.setObject(name as NSString, forKey: front) }
  }

  /// Controllers that only hold other screens, or that every screen of a
  /// framework shares. Their names say nothing to a reader.
  private static let plumbing: Set<String> = [
    "UIViewController", "UINavigationController", "UITabBarController", "UISplitViewController",
    "UIPageViewController", "UISearchController", "FlutterViewController", "RCTRootViewController",
    "RCTAlertController",
  ]

  /// SwiftUI's own wrappers around the view a developer wrote.
  private static let wrappers: Set<String> = ["ModifiedContent", "AnyView", "Optional", "TupleView", "Group", "EmptyView"]

  /// react-native-screens gives every route the same `RNSScreen`, and React
  /// Native every `Modal` the same host: they replaced the route's own name.
  private static func isReactPlumbing(_ raw: String) -> Bool {
    if raw.hasPrefix("RNS"), raw.dropFirst(3).first?.isUppercase == true { return true }
    return raw.hasPrefix("RCT") && raw.hasSuffix("ModalHostViewController")
  }

  /// The name a developer would recognise, or nil for the plumbing around the
  /// app's screens (containers, the keyboard, private system controllers).
  static func name(of controller: UIViewController) -> String? {
    let raw = String(describing: type(of: controller))
    if let generic = raw.firstIndex(of: "<") {
      // A hosting controller is SwiftUI's wrapper; the view is in its generic
      // parameter, often under wrappers of its own.
      let parts = raw[generic...].split { "<>, ".contains($0) }.map(String.init)
      return parts.first { !wrappers.contains($0) && !$0.hasPrefix("_") }
    }
    if plumbing.contains(raw) || raw.hasPrefix("_") || isReactPlumbing(raw) || isSystemSheet(controller) { return nil }
    if raw.hasPrefix("UI"), ["Input", "Keyboard", "Editing", "Prediction", "TrackingElement"].contains(where: raw.contains) { return nil }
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
