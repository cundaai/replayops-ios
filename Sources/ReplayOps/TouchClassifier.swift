import Foundation

/// Decides what a finger did, from the geometry of the gesture alone.
///
/// Kept free of UIKit so the rule is unit-testable: the swizzle that observes
/// touches has no logic in it, and this has no dependency on a running app.
enum TouchClassifier {
  /// A drag shorter than this is a tap that wobbled, not a scroll.
  static let moveThreshold: Double = 12
  /// Held longer than this without moving is a long press.
  static let longPressSeconds: Double = 0.5

  static func classify(dx: Double, dy: Double, duration: Double, tapCount: Int) -> InteractionKind {
    let distance = (dx * dx + dy * dy).squareRoot()
    if distance > moveThreshold {
      // Vertical drags are almost always scrolling a list; horizontal ones are
      // navigation. Both matter, and they read differently in a replay.
      return abs(dy) > abs(dx) ? .scroll : .swipe
    }
    if duration > longPressSeconds { return .longPress }
    return tapCount >= 2 ? .doubleTap : .tap
  }
}
