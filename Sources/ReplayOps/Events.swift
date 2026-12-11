import Foundation

/// Wire model, mirroring `@replayops/rrweb-schema`. The numbers are the
/// contract with the collector and the player — they are appended to, never
/// renumbered, so a recording outlives the SDK version that produced it.
enum EventType: Int, Codable {
  case meta = 4
  case custom = 5
  case plugin = 6
  case nativeFrame = 7
  case nativeInteraction = 8
}

/// What the user did between two frames.
public enum InteractionKind: Int, Codable {
  case tap = 0
  case doubleTap = 1
  case longPress = 2
  case scroll = 3
  case swipe = 4
  case screenChange = 5
  case keyboardInput = 6
  case back = 7
}

/// `data` differs per event type, so the payload is built as JSON rather than
/// forcing every shape through one Codable struct.
struct ReplayEvent {
  let type: EventType
  let timestamp: Int64
  let data: [String: Any]

  var json: [String: Any] { ["type": type.rawValue, "timestamp": timestamp, "data": data] }
}

struct DeviceInfo {
  let browser: String
  let browserVersion: String
  let os: String
  let osVersion: String
  let deviceType: String
  let userAgent: String

  var json: [String: Any] {
    [
      "browser": browser, "browserVersion": browserVersion,
      "os": os, "osVersion": osVersion,
      "deviceType": deviceType, "userAgent": userAgent,
      "platform": "ios",
    ]
  }
}

/// The envelope POSTed to `/v1/collect`.
struct EventBatch {
  /// Wire schema version the collector validates against.
  static let schemaVersion = 1

  let projectId: String
  var sessionId: String
  let seq: Int
  let anonymousId: String
  var userId: String?
  let userTraits: [String: Any]?
  let events: [ReplayEvent]
  var entryScreen: String
  var currentScreen: String
  let device: DeviceInfo
  let screen: (width: Int, height: Int, dpr: Double)
  let language: String
  let timezone: String
  let environment: String
  var releaseVersion: String?
  let sdkVersion: String

  /// Screens travel as `app://` URLs: the collector validates these fields as
  /// URLs, and modelling a screen as one keeps journeys, funnels and path
  /// analysis working with no server-side special case for mobile.
  static func screenURL(_ name: String) -> String {
    let safe = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "Screen"
    return "app://\(safe)"
  }

  var json: [String: Any] {
    var meta: [String: Any] = [
      "entryUrl": EventBatch.screenURL(entryScreen),
      "currentUrl": EventBatch.screenURL(currentScreen),
      "referrer": "",
      "device": device.json,
      "screen": ["width": screen.width, "height": screen.height, "dpr": screen.dpr],
      "language": language,
      "timezone": timezone,
      "environment": environment,
      "sdkVersion": sdkVersion,
    ]
    if let releaseVersion { meta["releaseVersion"] = releaseVersion }

    var body: [String: Any] = [
      "v": EventBatch.schemaVersion,
      "projectId": projectId,
      "sessionId": sessionId,
      "seq": seq,
      "anonymousId": anonymousId,
      "events": events.map(\.json),
      "meta": meta,
      "sentAt": Clock.nowMs(),
    ]
    if let userId { body["userId"] = userId }
    if let userTraits { body["userTraits"] = userTraits }
    return body
  }
}

/// Plugin channels, matching the browser SDK so one pipeline serves both.
enum PluginName {
  static let network = "replayops/network"
  static let error = "replayops/error"
  static let console = "replayops/console"
  static let performance = "replayops/performance"
  static let webVitals = "replayops/webvitals"
}

enum Clock {
  /// Epoch milliseconds — the unit every timestamp on the wire uses.
  static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}
