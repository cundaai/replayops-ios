#if canImport(UIKit)
import UIKit

/// Which parts of the screen must never be captured.
///
/// The web SDK masks with `data-mask` attributes; the native equivalent is
/// marking a view. Text is masked by default (`maskAllText`), so the failure
/// mode of forgetting to mark something is a redacted recording rather than a
/// leaked one.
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
    lock.lock(); defer { lock.unlock() }
    return marked.contains(view)
  }

  /// Rects (in window coordinates) that must be painted over before encoding.
  @MainActor
  func maskedRects(in window: UIWindow, maskInputs: Bool, maskAllText: Bool, maskWebViews: Bool = true) -> [CGRect] {
    var rects: [CGRect] = []
    walk(window) { view in
      guard !view.isHidden, view.alpha > 0.01 else { return false } // skip subtree
      if isMarked(view) || Self.isAlwaysSensitive(view)
        || Self.isOpaqueRenderer(view)
        || (maskWebViews && Self.isWebView(view))
        || (maskInputs && Self.isTextInput(view))
        || (maskAllText && Self.carriesText(view)) {
        let rect = view.convert(view.bounds, to: window)
        if rect.width > 1, rect.height > 1 { rects.append(rect) }
        return false // no need to descend into something already covered
      }
      // SwiftUI on iOS 26 draws text as layers with no view behind them, so
      // the view walk above never meets it. Its subviews' layers are walked
      // as views; the rest of this view's layer tree is searched here.
      if maskAllText { collectTextLayers(in: view.layer, window: window, into: &rects) }
      return true
    }
    return rects
  }

  /// View-less layers under `layer` that hold text. Layers that back a view
  /// are left to the view walk, which knows about marks and inputs.
  @MainActor
  private func collectTextLayers(in layer: CALayer, window: UIWindow, into rects: inout [CGRect], depth: Int = 0) {
    guard depth < 64 else { return }
    for sub in layer.sublayers ?? [] {
      if sub.delegate is UIView { continue }
      if sub.isHidden || sub.opacity < 0.01 { continue }
      if Self.isSwiftUITextRenderer(NSStringFromClass(type(of: sub))) {
        let rect = sub.convert(sub.bounds, to: window.layer)
        if rect.width > 1, rect.height > 1 { rects.append(rect) }
        continue
      }
      collectTextLayers(in: sub, window: window, into: &rects, depth: depth + 1)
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
    // SwiftUI `Text` before iOS 26 (a view; iOS 26 uses a layer, see above).
    return isSwiftUITextRenderer(NSStringFromClass(type(of: view)))
  }

  /// Depth-first walk; the visitor returns false to skip a subtree.
  @MainActor
  private func walk(_ view: UIView, _ visit: (UIView) -> Bool) {
    guard visit(view) else { return }
    for sub in view.subviews { walk(sub, visit) }
  }
}

#endif
