#if canImport(UIKit)
import UIKit

/// Which parts of the screen must never be captured.
///
/// The web SDK masks with `data-mask` attributes; the native equivalent is
/// marking a view. What the user types is masked by default; `maskAllText`
/// covers every label too.
///
/// SwiftUI (0.5.0): `TextField` and `SecureField` are still `UITextField`s on
/// iOS 26 and are caught as inputs; `Text` is drawn as a view-less layer
/// there, found by walking the layer tree (`collectTextLayers`); anything
/// else private is marked with the `.replayOpsMask()` modifier. Layer-tree
/// matching follows the approach of the MIT-licensed sentry-cocoa
/// (`SentryUIRedactBuilder`, getsentry/sentry-cocoa#7781); no code is copied.
public final class PrivacyRegistry {
  /// Views the host app marked explicitly. Weak, so marking a view never keeps
  /// a screen alive after it is dismissed.
  private let marked = NSHashTable<UIView>.weakObjects()
  private let lock = NSLock()

  public func mask(_ view: UIView) {
    lock.lock(); defer { lock.unlock() }
    marked.add(view)
  }

  public func unmask(_ view: UIView) {
    lock.lock(); defer { lock.unlock() }
    marked.remove(view)
  }

  func isMarked(_ view: UIView) -> Bool {
    if Self.isReactMask(view) { return true }
    lock.lock(); defer { lock.unlock() }
    return marked.contains(view)
  }

  /// Whether a touched view is private: it or a view around it is marked, or a
  /// marked view lies over the point (SwiftUI's `.replayOpsMask()` puts its
  /// marker beside the content, not around it).
  @MainActor
  func hides(_ view: UIView, at point: CGPoint, in window: UIWindow) -> Bool {
    var next: UIView? = view
    while let v = next {
      if isMarked(v) { return true }
      next = v.superview
    }
    lock.lock()
    let views = marked.allObjects
    lock.unlock()
    return views.contains { $0.window === window && $0.convert($0.bounds, to: window).contains(point) }
  }

  /// Whether anything inside a view is marked.
  @MainActor
  func holdsPrivate(_ view: UIView) -> Bool {
    view.subviews.contains { isMarked($0) || holdsPrivate($0) }
  }

  /// `ReplayOpsMask` in React Native is known by its nativeID from the moment
  /// it is on screen; its `mask` call comes over the bridge, after it may have
  /// been drawn.
  private static func isReactMask(_ view: UIView) -> Bool {
    guard isReactApp else { return false }
    return reactNativeId(view)?.hasPrefix(reactMaskPrefix) == true
  }

  /// What `ReplayOpsMask` in React Native starts its nativeID with.
  static let reactMaskPrefix = "replayops-mask-"
  private static let isReactApp =
    NSClassFromString("RCTViewComponentView") != nil || NSClassFromString("RCTRootView") != nil

  /// The `nativeID` of a React Native view. The new architecture keeps it in a
  /// property of its own (`nativeId`) and leaves the old one, which every view
  /// answers to, empty.
  public static func reactNativeId(_ view: UIView) -> String? {
    for key in ["nativeId", "nativeID"] where view.responds(to: NSSelectorFromString(key)) {
      if let id = view.value(forKey: key) as? String, !id.isEmpty { return id }
    }
    return nil
  }

  /// What to paint over, and whether any of it is still moving.
  struct Regions {
    var rects: [CGRect] = []
    /// The layer behind each rect, in the same order.
    var layers: [CALayer] = []
    /// Something private is mid-animation: where it is drawn and where a mask
    /// is measured can differ by a few points.
    var moving = false
  }

  /// Rects (in window coordinates) that must be painted over before encoding.
  @MainActor
  func maskedRects(in window: UIWindow, maskInputs: Bool, maskAllText: Bool, maskWebViews: Bool = true) -> [CGRect] {
    regions(in: window, maskInputs: maskInputs, maskAllText: maskAllText, maskWebViews: maskWebViews).rects
  }

  @MainActor
  func regions(in window: UIWindow, maskInputs: Bool, maskAllText: Bool, maskWebViews: Bool = true) -> Regions {
    var out = Regions()
    walk(window) { view in
      guard Self.isDrawn(view.layer) else { return false } // skip subtree
      // The old screen drawn by the render server, as pixels: a CATransition
      // (on the window itself when an app swaps its root controller), or a UIKit
      // snapshot. Its text fields are in no view tree any more.
      if Self.showsOldPixels(view) {
        out.moving = true
        add(view.layer, in: window, to: &out)
        return false
      }
      if isMarked(view) || Self.isAlwaysSensitive(view)
        || Self.isOpaqueRenderer(view)
        || (maskWebViews && Self.isWebView(view))
        || (maskInputs && Self.isTextInput(view))
        || (maskAllText && Self.carriesText(view)) {
        add(view.layer, in: window, to: &out)
        return false // no need to descend into something already covered
      }
      // SwiftUI on iOS 26 draws text as layers with no view behind them, so
      // the view walk above never meets it. Its subviews' layers are walked
      // as views; the rest of this view's layer tree is searched here.
      if maskAllText { collectTextLayers(in: view.layer, window: window, into: &out) }
      return true
    }
    return out
  }

  /// Adds a layer where it is drawn now. During a push, pop or modal the model
  /// layer already sits at its final place while the pixels are still on their
  /// way (0.6.0 masked the final place and left the typed text readable), so
  /// both places are covered.
  @MainActor
  private func add(_ layer: CALayer, in window: UIWindow, to out: inout Regions) {
    let model = layer.convert(layer.bounds, to: window.layer)
    var rect = model
    if let shown = layer.presentation() {
      let now = shown.convert(shown.bounds, to: window.layer.presentation() ?? window.layer)
      if !Self.isClose(now, model) { out.moving = true }
      rect = model.union(now)
    }
    if rect.width > 1, rect.height > 1 {
      out.rects.append(rect)
      out.layers.append(layer)
    }
  }

  static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
  }

  /// Visible now or in the model: a view fading out has a model opacity of 0
  /// from the first moment and stays readable until the end.
  static func isDrawn(_ layer: CALayer) -> Bool {
    if !layer.isHidden, layer.opacity > 0.01 { return true }
    guard let shown = layer.presentation() else { return false }
    return !shown.isHidden && shown.opacity > 0.01
  }

  static func showsOldPixels(_ view: UIView) -> Bool {
    if NSStringFromClass(type(of: view)).hasSuffix("UIReplicantView") { return true }
    guard let keys = view.layer.animationKeys() else { return false }
    return keys.contains { view.layer.animation(forKey: $0) is CATransition }
  }

  /// View-less layers under `layer` that hold text. Layers that back a view
  /// are left to the view walk, which knows about marks and inputs.
  @MainActor
  private func collectTextLayers(in layer: CALayer, window: UIWindow, into out: inout Regions, depth: Int = 0) {
    guard depth < 64 else { return }
    for sub in layer.sublayers ?? [] {
      if sub.delegate is UIView { continue }
      if !Self.isDrawn(sub) { continue }
      if Self.isSwiftUITextRenderer(NSStringFromClass(type(of: sub))) {
        add(sub, in: window, to: &out)
        continue
      }
      collectTextLayers(in: sub, window: window, into: &out, depth: depth + 1)
    }
  }

  /// What SwiftUI draws `Text` with. Before iOS 26 a view
  /// (`SwiftUI.CGDrawingView`); from iOS 26 a bare layer
  /// (`_TtC7SwiftUIP33_…14CGDrawingLayer`, a private class whose mangled
  /// name changes with the file it lives in, so only its ending is matched).
  /// Measured on the iOS 26.5 simulator; the same names are what other
  /// replay SDKs match. Shapes drawn the same way are masked with the text,
  /// the safe side to err on.
  static func isSwiftUITextRenderer(_ className: String) -> Bool {
    guard className.contains("SwiftUI") else { return false }
    return className.hasSuffix("CGDrawingLayer") || className.hasSuffix("CGDrawingView")
  }

  /// A web view draws its page itself; its inputs are DOM elements the view
  /// walk can't see, so the only safe default is to cover the whole view.
  static func isWebView(_ view: UIView) -> Bool {
    guard let cls = NSClassFromString("WKWebView") else { return false }
    return view.isKind(of: cls)
  }

  /// Views whose content is drawn by another engine (Flutter) and holds text
  /// fields this walk can't find. Covered whole: without the engine's own
  /// plugin there is no way to tell a label from a password field. The Flutter
  /// plugin replaces window capture with frames it masks itself.
  static func isOpaqueRenderer(_ view: UIView) -> Bool {
    let name = NSStringFromClass(type(of: view))
    return name == "FlutterView" || name.hasSuffix(".FlutterView")
  }

  /// Anything the user types into.
  private static func isTextInput(_ view: UIView) -> Bool {
    view is UITextField || view is UITextView || view is UISearchTextField
  }

  /// Masked no matter how the SDK is configured — the native counterpart of the
  /// web SDK's password/card/national-id floor, so a misconfiguration can't
  /// turn a password field into a recording.
  private static func isAlwaysSensitive(_ view: UIView) -> Bool {
    guard let field = view as? UITextField else { return false }
    if field.isSecureTextEntry { return true }
    switch field.textContentType {
    case .some(.password), .some(.newPassword), .some(.oneTimeCode),
         .some(.creditCardNumber), .some(.telephoneNumber):
      return true
    default:
      return false
    }
  }

  /// Every text-bearing view, for apps that opt into masking all of it.
  private static func carriesText(_ view: UIView) -> Bool {
    if let label = view as? UILabel { return !(label.text ?? "").isEmpty }
    if isTextInput(view) { return true }
    let name = NSStringFromClass(type(of: view))
    // SwiftUI `Text` before iOS 26 (a view; iOS 26 uses a layer, see above).
    return isSwiftUITextRenderer(name) || isReactText(name)
  }

  /// React Native draws `Text` itself, in views that are no labels: the new
  /// architecture's paragraph, and the old one's text view.
  static func isReactText(_ className: String) -> Bool {
    className.hasPrefix("RCTParagraph") || className == "RCTTextView"
  }

  /// Depth-first walk; the visitor returns false to skip a subtree.
  @MainActor
  private func walk(_ view: UIView, _ visit: (UIView) -> Bool) {
    guard visit(view) else { return }
    for sub in view.subviews { walk(sub, visit) }
  }
}

#endif
