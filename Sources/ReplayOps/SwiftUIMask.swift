#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit

/// `ReplayOps.mask(_:)` for SwiftUI.
///
/// A SwiftUI view is not a `UIView` the app can hand to `mask(_:)`, and on
/// iOS 26 most of them are not backed by any view at all, only by layers. The
/// modifier lays a transparent, untouchable `UIView` over the content, the
/// same size and place, and marks that: whatever SwiftUI draws underneath is
/// covered in every frame, whichever way it is rendered. The marker goes away
/// with the view.
///
/// ```swift
/// Text(account.iban).replayOpsMask()
/// ```
@available(iOS 13.0, tvOS 13.0, *)
public extension View {
  /// Never capture this view's pixels (text, images, anything inside it).
  func replayOpsMask() -> some View {
    overlay(ReplayOpsMaskMarker().allowsHitTesting(false).accessibilityHidden(true))
  }

  /// The name a tap on this view gets in the replay. SwiftUI draws a button
  /// without a view of its own, so without this a tap says only which screen
  /// it was on.
  ///
  /// ```swift
  /// Button("Pay") { pay() }.replayOpsName("Pay")
  /// ```
  func replayOpsName(_ name: String) -> some View {
    overlay(ReplayOpsNameMarker(name: name).allowsHitTesting(false).accessibilityHidden(true))
  }
}

@available(iOS 13.0, tvOS 13.0, *)
struct ReplayOpsMaskMarker: UIViewRepresentable {
  func makeUIView(context: Context) -> MarkerView {
    let view = MarkerView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    view.isAccessibilityElement = false
    ReplayOps.mask(view)
    return view
  }

  func updateUIView(_ view: MarkerView, context: Context) {}

  static func dismantleUIView(_ view: MarkerView, coordinator: ()) {
    ReplayOps.unmask(view)
  }

  /// Its own class, so the marker is recognisable in a view dump.
  final class MarkerView: UIView {}
}

@available(iOS 13.0, tvOS 13.0, *)
struct ReplayOpsNameMarker: UIViewRepresentable {
  let name: String

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    view.isAccessibilityElement = false
    return view
  }

  func updateUIView(_ view: UIView, context: Context) { ReplayOps.setName(name, for: view) }

  static func dismantleUIView(_ view: UIView, coordinator: ()) { ReplayOps.setName(nil, for: view) }
}
#endif
