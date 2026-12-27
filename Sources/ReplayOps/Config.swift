import Foundation

/// How the SDK behaves in a host app. Only the first three are required; the
/// defaults are chosen so a customer who sets nothing else still gets a
/// recording that is cheap on battery and safe on privacy.
public struct ReplayOpsConfig {
  public let projectId: String
  /// Public ingest key — embedded in the app, scoped to one project.
  public let apiKey: String
  /// Collector base URL, e.g. `https://replayops.ai`.
  public let endpoint: String

  /// Fraction of app launches actually recorded (0…1).
  public var samplingRate: Double = 1.0
  public var environment: String = "production"
  /// Ties a session to an uploaded symbol file for readable crash traces.
  public var releaseVersion: String?

  /// Minimum gap between captured frames. Capture is change-driven on top of
  /// this: an idle screen produces no frames at all.
  public var minFrameIntervalMs: Int = 400
  /// How often a screen that doesn't change is sent again while an operator is
  /// watching live. A recording carries an unchanged screen once.
  public var maxFrameIntervalMs: Int = 5_000
  /// Frame resolution as a fraction of the screen's **logical points**.
  ///
  /// 1.0 means one pixel per point — the same fidelity the browser SDK records
  /// (CSS pixels), and the resolution the player draws at, so the image lands
  /// on its canvas 1:1 with no resampling. Lower values trade legibility for
  /// bytes: at 0.4 a phone screen encodes to roughly 160×350, which the player
  /// then has to stretch 2.5×, and body text stops being readable.
  public var frameScale: CGFloat = 1.0
  public var frameQuality: CGFloat = 0.6

  /// Longest edge, in pixels, a frame may reach. Guards large screens: an iPad
  /// has ~4× a phone's area, and frame cost scales with it. Applied on top of
  /// `frameScale`, never above it.
  public var maxFrameDimension: CGFloat = 1_200

  /// Upload when either threshold is hit — whichever comes first.
  public var maxBatchEvents: Int = 12
  public var flushIntervalMs: Int = 10_000

  /// Mask what the user types — every text field and text view. On by default,
  /// matching the web SDK's `maskInputs`: typed values are the ones that are
  /// almost always personal. Secure fields are masked regardless of this.
  public var maskInputs: Bool = true

  /// Mask *every* label too, not just inputs. Off by default: a replay where
  /// all text is a black rectangle can't be read, and the web SDK doesn't do
  /// this either. Turn it on for apps that display sensitive data everywhere
  /// (health, banking), or mark the specific views with `ReplayOps.mask(_:)`.
  public var maskAllText: Bool = false

  /// Record the app's HTTP traffic (method, URL, status, duration — never
  /// bodies or headers). Sees requests made through the shared session and
  /// sessions built from `URLSessionConfiguration.default`; a session with a
  /// hand-built configuration needs `configuration.protocolClasses` to include
  /// ours, which `ReplayOps.instrument(_:)` does for you.
  public var recordNetwork: Bool = true

  /// Mask every web view as a whole. A web view's text fields are not UIKit
  /// views, so the input masking above can't see into them. On by default;
  /// turn it off only when the page itself runs the ReplayOps browser SDK (or
  /// shows nothing personal).
  public var maskWebViews: Bool = true

  /// Record crashes, so a session that ends in one says so: uncaught
  /// exceptions and fatal signals (Swift runtime failures, memory errors). The
  /// report is written to disk and sent on the next launch.
  public var recordCrashes: Bool = true
  /// The app runs on a managed runtime that uses SIGSEGV itself (.NET's Mono).
  /// Its handler is asked first, and what it turns into an exception is no
  /// crash. Set by the .NET package; an app has no use for it.
  public var managedRuntime: Bool = false

  /// Report the main thread being unresponsive for longer than
  /// `appHangThresholdMs`, with where it was stuck.
  public var recordHangs: Bool = true
  public var appHangThresholdMs: Int = 2_000

  /// Frames per second, memory, slow and frozen frames, launch time.
  public var recordPerformance: Bool = true

  /// Don't record anything until `ReplayOps.optIn()` has been called (and
  /// remembered). For apps that ask for consent first (KVKK/GDPR).
  public var requireConsent: Bool = false

  /// Where frames come from. `.window` captures the app's own window, which is
  /// right for UIKit, SwiftUI and React Native. `.external` is for engines that
  /// draw their own pixels (Flutter): the engine's plugin renders and masks the
  /// frame itself and hands it over with `ReplayOps.submitFrame`.
  public var frameSource: FrameSource = .window

  /// Name screens after the view controllers that appear. Turn it off when the
  /// app names every screen itself with `ReplayOps.setScreen` and its view
  /// controllers are a framework's plumbing (.NET MAUI's Shell renderers).
  /// Going back is still recorded.
  public var autoScreenNames: Bool = true

  /// Put the session on the operator's Live screen and allow co-watching.
  /// Frames go over the wire only while someone is actually watching.
  public var live: Bool = true

  /// Show a chat panel when the operator writes to the user during Live, so
  /// support can talk to them while watching. Set `ReplayOps.onLiveChat` to
  /// show the messages in your own UI instead.
  public var liveChat: Bool = true

  /// Logs what is captured and what the collector answers. For integration
  /// work only — leave it off in a shipped app.
  public var debugLogging: Bool = false

  public enum FrameSource { case window, external }

  public init(projectId: String, apiKey: String, endpoint: String) {
    self.projectId = projectId
    self.apiKey = apiKey
    self.endpoint = endpoint
  }
}
