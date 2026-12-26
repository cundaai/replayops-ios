#if canImport(UIKit)
import UIKit

/// Turns the app's current screen into a frame the player can draw.
///
/// The capture is of our own window only — no system screen-recording
/// permission is involved, and nothing outside the app is ever visible. Masked
/// views are painted over *before* the image is encoded, so a masked value
/// never exists in the bytes that leave the device, which is the same promise
/// the web SDK makes by masking during serialization.
final class FrameCapturer {
  private let config: ReplayOpsConfig
  private let privacy: PrivacyRegistry
  /// The panel's input-masking choice, which wins over `config.maskInputs`.
  let policy: RemotePolicy
  /// Fingerprint of the last encoded frame — an unchanged screen is not resent.
  private var lastSignature: Int?
  /// Renderers own a backing store sized to their target, so building a new one
  /// for every frame churns a full-screen buffer several times a second. The
  /// size only changes on rotation or a window resize, so one is kept per size.
  private var renderer: UIGraphicsImageRenderer?
  private var rendererSize: CGSize = .zero

  /// Since when frames have been held back because the screen is moving.
  private var movingSince: Date?
  /// Longer than any system transition. Past it the frame is taken anyway,
  /// with the masks grown over the distance they moved.
  static var longestHold: TimeInterval = 1.5

  init(config: ReplayOpsConfig, privacy: PrivacyRegistry, policy: RemotePolicy = RemotePolicy()) {
    self.config = config
    self.privacy = privacy
    self.policy = policy
  }

  struct Frame {
    let dataURI: String
    /// Logical points, so the player scales without knowing the device.
    let width: Int
    let height: Int
  }

  /// How long before the pixels `measure` is taken: a few screen refreshes.
  static let lead: TimeInterval = 0.05

  /// Where the private views are now, for the capture that follows. The pixels
  /// can be a refresh or two older than the view tree, so a field removed just
  /// before a capture is still in them; only this knows where it was.
  @MainActor
  func measure() -> PrivacyRegistry.Regions? {
    let windows = Self.windows()
    return windows.isEmpty ? nil : regions(in: windows)
  }

  /// Captures the key window and the app's windows under it: a React Native
  /// `Alert` opens in a window of its own, over the screen. Returns nil when nothing changed since the last
  /// frame, so an idle screen costs one render and no upload.
  @MainActor
  func capture(force: Bool, measured: PrivacyRegistry.Regions? = nil) -> Frame? {
    let windows = Self.windows()
    guard let size = windows.first?.bounds.size else { return nil }
    guard size.width > 0, size.height > 0 else { return nil }

    // What was changed in this turn of the run loop is not drawn yet: a field
    // just removed would be in the pixels and not in the view tree.
    CATransaction.flush()
    // No frame in the middle of a push, pop or modal. The next tick, a moment
    // later, shows the screen it ended on. (The approach of PostHog's
    // MIT-licensed iOS SDK; no code is copied.)
    let before = regions(in: windows)
    let transitioning = windows.contains { Self.isTransitioning($0.rootViewController) }
    if before.moving || transitioning {
      let since = movingSince ?? Date()
      movingSince = since
      // A back swipe can be held for seconds; it does end.
      if Date().timeIntervalSince(since) < Self.longestHold * (transitioning ? 6 : 1) { return nil }
    } else {
      movingSince = nil
    }

    let scale = effectiveScale(for: size)
    let target = CGSize(width: size.width * scale, height: size.height * scale)
    let image = renderer(for: target).image { ctx in
      ctx.cgContext.scaleBy(x: scale, y: scale)
      // afterScreenUpdates: false — waiting for a commit here would stutter the
      // app on every capture, and the frame is allowed to be one tick stale.
      windows[0].drawHierarchy(in: windows[0].bounds, afterScreenUpdates: false)
      for window in windows.dropFirst() { Self.picture(of: window, scale: scale).draw(in: window.frame) }
      // All masks last, those of a covered window as well: an alert is made of
      // glass (iOS 26), and a field under it is readable through it.
      paint(Self.earlier(measured, before) + Self.swept(before.rects, regions(in: windows).rects), in: ctx.cgContext)
    }

    guard let jpeg = image.jpegData(compressionQuality: config.frameQuality) else { return nil }
    let signature = jpeg.hashValue
    if !force, signature == lastSignature { return nil }
    lastSignature = signature

    return Frame(
      dataURI: "data:image/jpeg;base64,\(jpeg.base64EncodedString())",
      width: Int(size.width),
      height: Int(size.height)
    )
  }

  /// Encodes a frame an engine rendered and masked itself (Flutter). Raw RGBA,
  /// 8 bits per channel, already at the logical size it reports.
  func encodeExternal(rgba: Data, width: Int, height: Int, force: Bool) -> Frame? {
    guard width > 0, height > 0, rgba.count >= width * height * 4,
          let provider = CGDataProvider(data: rgba as CFData),
          let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { return nil }
    let size = CGSize(width: width, height: height)
    let scale = effectiveScale(for: size)
    let target = CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
    let image = renderer(for: target).image { ctx in
      UIImage(cgImage: cg).draw(in: CGRect(origin: .zero, size: target))
    }
    guard let jpeg = image.jpegData(compressionQuality: config.frameQuality) else { return nil }
    let signature = jpeg.hashValue
    if !force, signature == lastSignature { return nil }
    lastSignature = signature
    return Frame(dataURI: "data:image/jpeg;base64,\(jpeg.base64EncodedString())", width: width, height: height)
  }

  /// A window over another one. Drawn on its own first: `drawHierarchy` writes
  /// its empty parts too, and would black out the window below.
  @MainActor
  private static func picture(of window: UIWindow, scale: CGFloat) -> UIImage {
    let format = UIGraphicsImageRendererFormat.preferred()
    format.opaque = false
    format.scale = scale
    return UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
      window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
    }
  }

  /// Marks the frame dirty so the next capture is emitted even if the pixels
  /// happen to hash the same (used after a screen change).
  func invalidate() { lastSignature = nil }

  private func renderer(for target: CGSize) -> UIGraphicsImageRenderer {
    if let cached = renderer, rendererSize == target { return cached }
    let made = UIGraphicsImageRenderer(size: target, format: opaqueFormat())
    renderer = made
    rendererSize = target
    return made
  }

  private func effectiveScale(for size: CGSize) -> CGFloat {
    FrameScale.effective(configured: config.frameScale, size: size, cap: config.maxFrameDimension)
  }

  /// Fills masked regions with an opaque block. Drawn in window coordinates and
  /// in the same scaled context as the hierarchy, so it lands exactly over the
  /// view no matter how it is nested or transformed.
  private func paint(_ rects: [CGRect], in ctx: CGContext) {
    guard !rects.isEmpty else { return }
    ctx.setFillColor(UIColor(white: 0.15, alpha: 1).cgColor)
    // A point more on every side: scaling blends edge pixels.
    for rect in rects { ctx.fill(rect.insetBy(dx: -1, dy: -1)) }
  }

  @MainActor
  func regions(in windows: [UIWindow]) -> PrivacyRegistry.Regions {
    var all = PrivacyRegistry.Regions()
    for window in windows {
      let own = privacy.regions(in: window, maskInputs: policy.maskInputs(configured: config.maskInputs),
                                maskAllText: config.maskAllText, maskWebViews: config.maskWebViews)
      all.rects += own.rects.map { $0.offsetBy(dx: window.frame.minX, dy: window.frame.minY) }
      all.layers += own.layers
      all.moving = all.moving || own.moving
    }
    return all
  }

  /// Where private views were a moment ago and are not any more. A view that
  /// left is covered where it was; one that moved without an animation (a React
  /// Native or SwiftUI update puts it straight in its new place) is still drawn
  /// at the old one, so the whole way is covered.
  static func earlier(_ measured: PrivacyRegistry.Regions?, _ now: PrivacyRegistry.Regions) -> [CGRect] {
    guard let measured else { return [] }
    let places = Dictionary(zip(now.layers.map(ObjectIdentifier.init), now.rects), uniquingKeysWith: { $0.union($1) })
    return zip(measured.layers, measured.rects).compactMap { layer, was in
      guard let place = places[ObjectIdentifier(layer)] else { return was }
      return PrivacyRegistry.isClose(was, place) ? nil : was.union(place)
    }
  }

  /// Masks measured before and after the pixels were drawn, joined, and grown
  /// by how far they moved in between: the drawn position lies in that range.
  static func swept(_ before: [CGRect], _ after: [CGRect]) -> [CGRect] {
    guard before.count == after.count else { return before + after }
    return zip(before, after).map { a, b in
      let dx = max(abs(a.minX - b.minX), abs(a.maxX - b.maxX))
      let dy = max(abs(a.minY - b.minY), abs(a.maxY - b.maxY))
      return a.union(b).insetBy(dx: -dx, dy: -dy)
    }
  }

  @MainActor
  static func isTransitioning(_ controller: UIViewController?) -> Bool {
    guard let controller else { return false }
    return controller.transitionCoordinator != nil
      || isTransitioning(controller.presentedViewController)
      || controller.children.contains { isTransitioning($0) }
  }

  private func opaqueFormat() -> UIGraphicsImageRendererFormat {
    let format = UIGraphicsImageRendererFormat.preferred()
    format.opaque = true
    // One pixel per point. Rendering at the device's 2×/3× scale on top of
    // frameScale would multiply the bytes for detail the player never shows —
    // it draws the frame at the point size the event reports.
    format.scale = 1
    return format
  }

  /// The key window and the visible ones of its scene under it, lowest first.
  @MainActor
  static func windows() -> [UIWindow] { keyWindow().map { windows(upTo: $0) } ?? [] }

  @MainActor
  static func windows(upTo key: UIWindow) -> [UIWindow] {
    let under = (key.windowScene?.windows ?? []).filter {
      $0 !== key && $0.windowLevel.rawValue <= key.windowLevel.rawValue && PrivacyRegistry.isDrawn($0.layer) && !isKeyboard($0)
    }
    return under.enumerated().sorted { ($0.element.windowLevel.rawValue, $0.offset) < ($1.element.windowLevel.rawValue, $1.offset) }.map(\.element) + [key]
  }

  /// The system's windows for the keyboard are never part of a frame.
  private static func isKeyboard(_ window: UIWindow) -> Bool {
    let name = NSStringFromClass(type(of: window))
    return name.contains("TextEffects") || name.contains("Keyboard")
  }

  @MainActor
  static func keyWindow() -> UIWindow? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
      .first { $0.isKeyWindow } ??
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows)
        .first
  }
}

#endif
