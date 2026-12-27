#if canImport(UIKit)
import UIKit

/// The SDK for Objective-C apps. `ReplayOps` itself is a Swift enum, which
/// Objective-C cannot see; this class forwards to it one to one.
///
/// ```objc
/// @import ReplayOps;
///
/// ROConfig *config = [[ROConfig alloc] initWithProjectId:@"…" apiKey:@"ro_live_…"
///                                               endpoint:@"https://replayops.ai"];
/// config.maskAllText = YES;
/// [ROReplayOps startWithConfig:config];
/// [ROReplayOps track:@"checkout" properties:@{@"step": @2}];
/// ```
@objc(ROReplayOps)
public final class ReplayOpsObjC: NSObject {
  private override init() { super.init() }

  @objc public static var sdkVersion: String { ReplayOps.sdkVersion }

  @objc(startWithConfig:)
  public static func start(_ config: ReplayOpsObjCConfig) { ReplayOps.start(config.swiftConfig) }

  @objc public static func stop() { ReplayOps.stop() }

  /// The user's reply to the operator watching this session during Live.
  @objc(sendLiveChat:)
  public static func sendLiveChat(_ text: String) { ReplayOps.sendLiveChat(text) }

  /// Messages the operator writes during Live; nil shows the SDK's own chat panel.
  @objc public static var onLiveChat: ((String) -> Void)? {
    get { ReplayOps.onLiveChat }
    set { ReplayOps.onLiveChat = newValue }
  }
  @objc public static func optIn() { ReplayOps.optIn() }
  @objc public static func optOut() { ReplayOps.optOut() }
  @objc public static var isOptedOut: Bool { ReplayOps.isOptedOut }

  @objc(identify:traits:)
  public static func identify(_ userId: String, traits: [String: Any]?) {
    ReplayOps.identify(userId: userId, traits: traits)
  }

  @objc(track:properties:)
  public static func track(_ name: String, properties: [String: Any]?) {
    ReplayOps.track(name, properties: properties ?? [:])
  }

  /// `level` is "debug", "info", "warn" or "error"; anything else is "info".
  @objc(log:level:)
  public static func log(_ message: String, level: String?) {
    ReplayOps.log(message, level: level.flatMap(ReplayOps.LogLevel.init(rawValue:)) ?? .info)
  }

  @objc(setScreen:)
  public static func setScreen(_ name: String) { ReplayOps.setScreen(name) }

  @objc(mask:)
  public static func mask(_ view: UIView) { ReplayOps.mask(view) }

  @objc(unmask:)
  public static func unmask(_ view: UIView) { ReplayOps.unmask(view) }

  /// See `ReplayOps.pauseTouchTracking()`: PIN and OTP screens.
  @objc public static func pauseTouchTracking() { ReplayOps.pauseTouchTracking() }
  @objc public static func resumeTouchTracking() { ReplayOps.resumeTouchTracking() }
  @objc public static var isTouchTrackingPaused: Bool { ReplayOps.isTouchTrackingPaused }

  @objc(instrument:)
  public static func instrument(_ configuration: URLSessionConfiguration) {
    ReplayOps.instrument(configuration)
  }

  /// An `NSError` the app caught and handled; see `ReplayOps.captureError`.
  @objc(captureError:message:)
  public static func captureError(_ error: NSError, message: String?) {
    ReplayOps.captureError(error, message: message)
  }

  /// A handled error whose stack the caller formats itself (the .NET package
  /// passes the managed stack); see `ReplayOps.captureError(message:stack:)`.
  @objc(captureErrorWithMessage:stack:)
  public static func captureError(message: String, stack: String) {
    ReplayOps.captureError(message: message, stack: stack)
  }

  /// An unhandled exception about to end the app; see `ReplayOps.noteFatalError`.
  @objc(noteFatalErrorWithMessage:stack:)
  public static func noteFatalError(message: String, stack: String) {
    ReplayOps.noteFatalError(message: message, stack: stack)
  }

  @objc public static var sessionId: String? { ReplayOps.sessionId }
}

/// `ReplayOpsConfig` for Objective-C. Same fields, same defaults.
@objc(ROConfig)
public final class ReplayOpsObjCConfig: NSObject {
  @objc public let projectId: String
  @objc public let apiKey: String
  @objc public let endpoint: String

  @objc public var samplingRate: Double
  @objc public var environment: String
  @objc public var releaseVersion: String?
  @objc public var minFrameIntervalMs: Int
  @objc public var maxFrameIntervalMs: Int
  @objc public var frameScale: CGFloat
  @objc public var frameQuality: CGFloat
  @objc public var maxFrameDimension: CGFloat
  @objc public var maxBatchEvents: Int
  @objc public var flushIntervalMs: Int
  @objc public var maskInputs: Bool
  @objc public var maskAllText: Bool
  @objc public var recordNetwork: Bool
  @objc public var maskWebViews: Bool
  @objc public var recordCrashes: Bool
  @objc public var managedRuntime: Bool
  @objc public var recordHangs: Bool
  @objc public var appHangThresholdMs: Int
  @objc public var recordPerformance: Bool
  @objc public var requireConsent: Bool
  @objc public var autoScreenNames: Bool
  @objc public var live: Bool
  @objc public var liveChat: Bool
  @objc public var debugLogging: Bool

  @objc(initWithProjectId:apiKey:endpoint:)
  public init(projectId: String, apiKey: String, endpoint: String) {
    let d = ReplayOpsConfig(projectId: projectId, apiKey: apiKey, endpoint: endpoint)
    self.projectId = projectId
    self.apiKey = apiKey
    self.endpoint = endpoint
    samplingRate = d.samplingRate
    environment = d.environment
    releaseVersion = d.releaseVersion
    minFrameIntervalMs = d.minFrameIntervalMs
    maxFrameIntervalMs = d.maxFrameIntervalMs
    frameScale = d.frameScale
    frameQuality = d.frameQuality
    maxFrameDimension = d.maxFrameDimension
    maxBatchEvents = d.maxBatchEvents
    flushIntervalMs = d.flushIntervalMs
    maskInputs = d.maskInputs
    maskAllText = d.maskAllText
    recordNetwork = d.recordNetwork
    maskWebViews = d.maskWebViews
    recordCrashes = d.recordCrashes
    managedRuntime = d.managedRuntime
    recordHangs = d.recordHangs
    appHangThresholdMs = d.appHangThresholdMs
    recordPerformance = d.recordPerformance
    requireConsent = d.requireConsent
    autoScreenNames = d.autoScreenNames
    live = d.live
    liveChat = d.liveChat
    debugLogging = d.debugLogging
    super.init()
  }

  var swiftConfig: ReplayOpsConfig {
    var c = ReplayOpsConfig(projectId: projectId, apiKey: apiKey, endpoint: endpoint)
    c.samplingRate = samplingRate
    c.environment = environment
    c.releaseVersion = releaseVersion
    c.minFrameIntervalMs = minFrameIntervalMs
    c.maxFrameIntervalMs = maxFrameIntervalMs
    c.frameScale = frameScale
    c.frameQuality = frameQuality
    c.maxFrameDimension = maxFrameDimension
    c.maxBatchEvents = maxBatchEvents
    c.flushIntervalMs = flushIntervalMs
    c.maskInputs = maskInputs
    c.maskAllText = maskAllText
    c.recordNetwork = recordNetwork
    c.maskWebViews = maskWebViews
    c.recordCrashes = recordCrashes
    c.managedRuntime = managedRuntime
    c.recordHangs = recordHangs
    c.appHangThresholdMs = appHangThresholdMs
    c.recordPerformance = recordPerformance
    c.requireConsent = requireConsent
    c.autoScreenNames = autoScreenNames
    c.live = live
    c.liveChat = liveChat
    c.debugLogging = debugLogging
    return c
  }
}
#endif
