import CoreGraphics

/// How large a captured frame should be.
///
/// A pure rule, deliberately kept out of the UIKit-only capturer: it decides
/// how a replay reads, and getting it wrong produces no crash — just a
/// recording whose text cannot be made out, noticed once a customer is already
/// recording. Here it can be tested on any platform.
enum FrameScale {
  /// `configured`, lowered just enough that the longest edge fits `cap`.
  ///
  /// Never raises it: a customer who asked for a cheaper recording keeps one.
  /// A `cap` of zero (or a degenerate size) means no cap.
  static func effective(configured: CGFloat, size: CGSize, cap: CGFloat) -> CGFloat {
    let longest = max(size.width, size.height)
    guard longest > 0, cap > 0 else { return configured }
    return min(configured, cap / longest)
  }
}
