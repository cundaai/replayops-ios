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

  /// Captures the key window. Returns nil when nothing changed since the last
  /// frame, so an idle screen costs one render and no upload.
  @MainActor
  func capture(force: Bool) -> Frame? {
    guard let window = Self.keyWindow() else { return nil }
    let size = window.bounds.size
    guard size.width > 0, size.height > 0 else { return nil }

    let scale = effectiveScale(for: size)
    let target = CGSize(width: size.width * scale, height: size.height * scale)
    let image = renderer(for: target).image { ctx in
      ctx.cgContext.scaleBy(x: scale, y: scale)
      // afterScreenUpdates: false — waiting for a commit here would stutter the
      // app on every capture, and the frame is allowed to be one tick stale.
      window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
      paintMasks(over: window, in: ctx.cgContext)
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
  @MainActor
  private func paintMasks(over window: UIWindow, in ctx: CGContext) {
    let regions = privacy.maskedRects(in: window, maskInputs: policy.maskInputs(configured: config.maskInputs), maskAllText: config.maskAllText,
                                      maskWebViews: config.maskWebViews)
    guard !regions.isEmpty else { return }
    ctx.setFillColor(UIColor(white: 0.15, alpha: 1).cgColor)
    for rect in regions { ctx.fill(rect) }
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
