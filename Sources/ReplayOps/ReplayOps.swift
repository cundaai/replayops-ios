#if canImport(UIKit)
import UIKit

/// Session replay for native iOS apps.
///
/// ```swift
/// ReplayOps.start(.init(projectId: "…", apiKey: "ro_live_…", endpoint: "https://replayops.ai"))
/// ```
///
/// A native app has no DOM, so instead of a mutation stream this records what
/// the screen actually looked like — masked and downscaled on the device —
/// plus the touches and screen changes between frames. Capture is
/// change-driven: an idle screen produces nothing.
public enum ReplayOps {
  public static let sdkVersion = "0.6.2"

  private static var recorder: SessionRecorder?
  /// The configuration `start` was given while it waited for consent.
  private static var waitingConfig: ReplayOpsConfig?
  /// Marking views is useful before `start` (at view-construction time), so the
  /// registry outlives any single recording.
  public static let privacy = PrivacyRegistry()

  /// Starts recording. Safe to call more than once — later calls are ignored.
  ///
  /// Nothing is recorded when the user has opted out, or when
  /// `config.requireConsent` is set and `optIn()` has not been called yet; in
  /// that case recording starts by itself on `optIn()`.
  public static func start(_ config: ReplayOpsConfig) {
    guard recorder == nil else { return }
    Log.enabled = config.debugLogging
    switch Consent.state {
    case .denied:
      Log.debug("not recording: the user opted out")
      return
    case .unknown where config.requireConsent:
      Log.debug("waiting for optIn() before recording")
      waitingConfig = config
      return
    default:
      break
    }
    guard Sampling.passes(config.samplingRate) else { return }
    let r = SessionRecorder(config: config, privacy: privacy)
    recorder = r
    r.start()
  }

  /// Stops recording and flushes what has been captured so far.
  public static func stop() {
    recorder?.stop()
    recorder = nil
  }

  /// The user agreed to be recorded. Remembered across launches; starts the
  /// recording `start` was holding back.
  public static func optIn() {
    Consent.state = .granted
    if let config = waitingConfig {
      waitingConfig = nil
      start(config)
    }
  }

  /// The user does not want to be recorded. Remembered across launches: stops
  /// the current recording, drops what has not been sent yet, and deletes the
  /// anonymous id and everything else the SDK stored on the device.
  public static func optOut() {
    Consent.state = .denied
    waitingConfig = nil
    recorder?.discard()
    recorder = nil
    Storage.wipe()
    SessionRecorder.forgetAnonymousId()
  }

  /// True after `optOut()` until the next `optIn()`.
  public static var isOptedOut: Bool { Consent.state == .denied }

  /// Attaches the application's own user to the session, the way `identify`
  /// does on the web — sessions before and after keep the same anonymous id, so
  /// the history stitches together.
  public static func identify(userId: String, traits: [String: Any]? = nil) {
    recorder?.identify(userId: userId, traits: traits)
  }

  /// Emits a named event onto the session timeline (funnel steps, milestones).
  public static func track(_ name: String, properties: [String: Any] = [:]) {
    recorder?.track(name, properties: properties)
  }

  public enum LogLevel: String { case debug, info, warn, error }

  /// A line in the replay's Console panel, at the moment it happened. `.error`
  /// lines also land in the Error Inbox, so this is the way to report an error
  /// the app caught and handled.
  public static func log(_ message: String, level: LogLevel = .info) {
    recorder?.log(message, level: level.rawValue)
  }

  /// Names the current screen yourself. Screens are detected automatically from
  /// view controllers; this is for cases where that name means nothing to a
  /// human (a generic container, a SwiftUI hosting controller).
  /// The name stays with the screen in front: coming back to it uses the same name.
  public static func setScreen(_ name: String) {
    if Thread.isMainThread { ScreenTracker.shared.named(name) } else { DispatchQueue.main.async { ScreenTracker.shared.named(name) } }
    recorder?.setScreen(name)
  }

  /// Messages the operator writes to the user during Live. Set it to show them
  /// in your own UI (and reply with `sendLiveChat`); left nil, the SDK shows its
  /// own chat panel unless `ReplayOpsConfig.liveChat` is off.
  public static var onLiveChat: ((String) -> Void)?

  /// Sends the user's reply to the operator watching this session.
  public static func sendLiveChat(_ text: String) {
    recorder?.sendLiveChat(text)
  }

  static func deliverLiveChat(_ text: String) {
    if let handler = onLiveChat { return handler(text) }
    guard recorder?.liveChatEnabled == true else { return }
    Task { @MainActor in
      LiveChatPanel.shared.show(operatorMessage: text) { reply in ReplayOps.sendLiveChat(reply) }
    }
  }

  static let names = NameRegistry()

  /// The name a tap on this view gets in the replay's steps, instead of its
  /// accessibility identifier or title. SwiftUI: `.replayOpsName("Pay")`.
  @MainActor
  public static func setName(_ name: String?, for view: UIView) { names.set(name, for: view) }

  /// Never capture this view's pixels. What the user types is masked by
  /// default; use this for labels, images, charts, signatures.
  public static func mask(_ view: UIView) { privacy.mask(view) }
  public static func unmask(_ view: UIView) { privacy.unmask(view) }

  /// Stops recording touches until `resumeTouchTracking()`: for PIN pads, OTP
  /// keypads and other screens where where a finger lands gives away what was
  /// typed. While paused no touch reaches the session (no position, no kind,
  /// no target), so it is missing from the replay, the heatmap, rage-tap
  /// detection and Live. Frames are still captured and still masked; mask the
  /// keypad itself too, so a key's pressed state can't show in a frame.
  ///
  /// Not tied to a recording: pausing before `start` holds for the recording
  /// that starts later, and it stays paused across `stop`/`start`.
  public static func pauseTouchTracking() { TouchTracker.shared.paused = true }

  /// Records touches again after `pauseTouchTracking()`.
  public static func resumeTouchTracking() { TouchTracker.shared.paused = false }

  /// True between `pauseTouchTracking()` and `resumeTouchTracking()`.
  public static var isTouchTrackingPaused: Bool { TouchTracker.shared.paused }

  /// Records a request the SDK cannot see itself: one made by an engine with
  /// its own HTTP stack (Dart's `HttpClient`, used by the Flutter plugin) or a
  /// C library. Method, URL, status (0 when there was no response) and
  /// duration; never headers or bodies. Requests to the ReplayOps endpoint and
  /// any `key` query parameter are left out, as for URLSession requests.
  public static func recordRequest(method: String, url: String, status: Int, durationMs: Int, error: String? = nil) {
    if let parsed = URL(string: url), NetworkCapturingProtocol.isOwn(parsed) { return }
    NetworkCapturingProtocol.onRequest?(method.uppercased(), NetworkCapturingProtocol.redacted(url), status, durationMs, error)
  }

  /// Adds network capture to a session built from a custom configuration.
  /// `URLSession.shared` and `.default`-based sessions are covered already.
  public static func instrument(_ configuration: URLSessionConfiguration) {
    var classes = configuration.protocolClasses ?? []
    guard !classes.contains(where: { $0 == NetworkCapturingProtocol.self }) else { return }
    classes.insert(NetworkCapturingProtocol.self, at: 0)
    configuration.protocolClasses = classes
  }

  /// A frame rendered and already masked by an engine that draws its own
  /// pixels (`config.frameSource = .external`, used by the Flutter plugin).
  /// Raw RGBA, 8 bits per channel, `width`×`height` logical points.
  public static func submitFrame(rgba: Data, width: Int, height: Int) {
    recorder?.submitExternalFrame(rgba: rgba, width: width, height: height)
  }

  /// A performance figure measured by an engine that draws its own frames
  /// (the Flutter plugin reports SLOW_FRAMES and FROZEN_FRAMES from Flutter's
  /// own frame timings). Shown in the replay's vitals panel.
  public static func recordVital(_ metric: String, value: Double) {
    recorder?.recordVital(metric, value: value)
  }

  /// An error the app caught and handled, reported with where it was caught
  /// to the Error Inbox (among the logged errors) and the replay's Console
  /// panel. Nothing else changes: the app keeps running as it decided to.
  public static func captureError(_ error: Error, message: String? = nil) {
    let head = "\(type(of: error)): \(String(describing: error))"
    let frames = Thread.callStackReturnAddresses.dropFirst().map { UInt64(truncating: $0) }
    recorder?.captureError(message: message.map { "\($0) (\(head))" } ?? head,
                           stack: Symbolicator.reportStack(Array(frames.prefix(40))))
  }

  /// A handled error from a runtime whose stack the SDK cannot walk itself,
  /// such as .NET: the caller passes the message and the stack as text (one
  /// `\tat …` line per frame, as Java prints them). Same destination as
  /// `captureError(_:message:)`.
  public static func captureError(message: String, stack: String) {
    recorder?.captureError(message: message, stack: String(stack.prefix(20_000)))
  }

  /// An exception that is about to end the app, from a runtime whose stack the
  /// SDK cannot walk (.NET). The crash report then carries this message and
  /// stack instead of a bare SIGABRT. Safe to call right before the abort: it
  /// writes nothing itself.
  public static func noteFatalError(message: String, stack: String) {
    CrashCapture.note(message: String(message.prefix(1000)), stack: String(stack.prefix(20_000)))
  }

  /// A heartbeat from a thread the SDK cannot watch itself, such as Flutter's
  /// Dart UI isolate or React Native's JS thread: call it from that thread
  /// every 250 ms while the app is in the foreground. A gap past
  /// `appHangThresholdMs` is reported as a hang of `thread` (Error Inbox, type
  /// CRASH). The Flutter and React Native packages do this for you.
  public static func heartbeat(thread: String) {
    recorder?.heartbeat(thread: thread)
  }

  /// A text field gained focus in UI the SDK cannot see (Flutter). Only that
  /// it did is recorded, never the content; it lets the dashboard spot forms
  /// left unfinished. Native fields are seen without this.
  public static func recordFieldFocus(target: String? = nil) {
    recorder?.recordMarker(.keyboardInput, target: target)
  }

  /// The user went back in UI the SDK cannot see (Flutter's navigator).
  public static func recordBack() {
    recorder?.recordMarker(.back, target: nil)
  }

  /// The thread stops beating on purpose (the app went to the background).
  public static func pauseHeartbeat(thread: String) {
    recorder?.pauseHeartbeat(thread: thread)
  }

  /// The current session id, for correlating with your own logs.
  public static var sessionId: String? { recorder?.sessionId }
}

enum Sampling {
  static func passes(_ rate: Double) -> Bool {
    if rate >= 1 { return true }
    if rate <= 0 { return false }
    return Double.random(in: 0..<1) < rate
  }
}

#endif

import Foundation

/// The user's recording choice, remembered across launches.
enum Consent {
  enum State: String { case unknown, granted, denied }
  private static let key = "ai.replayops.consent"

  static var state: State {
    get { State(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .unknown }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
  }
}
