#if canImport(UIKit)
import UIKit

/// Device and app facts that travel with every batch, shaped to the fields the
/// collector already stores for web sessions so mobile rows are filterable
/// alongside them.
enum DeviceProbe {
  static func info() -> DeviceInfo {
    let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    let name = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "App"
    let model = machineIdentifier()
    let os = UIDevice.current.systemVersion
    let idiom = UIDevice.current.userInterfaceIdiom
    return DeviceInfo(
      // "browser" is the schema's name for the client — for a native session
      // that is the host app itself, which is the useful thing to group by.
      browser: name,
      browserVersion: app,
      os: "iOS",
      osVersion: os,
      deviceType: idiom == .pad ? "tablet" : "mobile",
      // Not a browser UA, but the same role: one string that identifies the
      // client, kept raw so attribution can be re-derived later.
      userAgent: "ReplayOps-iOS/\(ReplayOps.sdkVersion) (\(model); iOS \(os); \(name)/\(app))"
    )
  }

  static func screen() -> (width: Int, height: Int, dpr: Double) {
    let b = UIScreen.main.bounds
    return (Int(b.width), Int(b.height), Double(UIScreen.main.scale))
  }

  /// e.g. "iPhone16,2" — the hardware model, which `UIDevice.model` doesn't give.
  private static func machineIdentifier() -> String {
    var info = utsname()
    uname(&info)
    let mirror = Mirror(reflecting: info.machine)
    let id = mirror.children.reduce(into: "") { acc, el in
      guard let v = el.value as? Int8, v != 0 else { return }
      acc.append(Character(UnicodeScalar(UInt8(v))))
    }
    return id.isEmpty ? "unknown" : id
  }
}

#endif
