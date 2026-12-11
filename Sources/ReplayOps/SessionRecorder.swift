#if canImport(UIKit)
import UIKit

/// Owns one recording: what to capture, when, and how it reaches the collector.
final class SessionRecorder {
  let sessionId = UUID().uuidString
  private let config: ReplayOpsConfig
  private let privacy: PrivacyRegistry
  private let capturer: FrameCapturer
  private let transport: Transport
  private let anonymousId: String

  private var userId: String?
  private var traits: [String: Any]?
  private var entryScreen = "Launch"
  private var currentScreen = "Launch"
  private var frameTimer: Timer?
  private var live: LiveChannel?
  private var lastFrameAt: TimeInterval = 0
  private var observers: [NSObjectProtocol] = []
  private var hangDetector: HangDetector?
  private var performance: PerformanceMonitor?
  private var seq = 0

  /// Anonymous id persists across launches so returning users stitch to one
  /// person, exactly like the web SDK's localStorage id.
  private static let anonymousIdKey = "ai.replayops.anonymousId"

  /// A crash report is filed under the session that crashed with a batch
  /// number far past any it could have reached, so it never replaces a stored
  /// chunk of that session.
  static let crashReportSeqBase = 900_000

  init(config: ReplayOpsConfig, privacy: PrivacyRegistry) {
    self.config = config
    self.privacy = privacy
    self.capturer = FrameCapturer(config: config, privacy: privacy)
    self.transport = Transport(config: config)

    if let saved = UserDefaults.standard.string(forKey: Self.anonymousIdKey) {
      anonymousId = saved
    } else {
      let fresh = "anon_\(UUID().uuidString.prefix(20))"
      UserDefaults.standard.set(fresh, forKey: Self.anonymousIdKey)
      anonymousId = fresh
    }
  }

  static func forgetAnonymousId() {
    UserDefaults.standard.removeObject(forKey: anonymousIdKey)
  }

  func start() {
    transport.makeBatch = { [weak self] events, seq in self!.batch(events: events, seq: seq) }
    transport.onSeq = { [weak self] seq in
      DispatchQueue.main.async { self?.seq = seq; self?.updateCrashContext() }
    }
    // Read before anything can overwrite it: the previous launch's crash.
    if let report = CrashCapture.takePendingReport() { sendCrashReport(report) }
    transport.start()

    TouchTracker.install()
    ScreenTracker.install()
    TouchTracker.shared.onTouch = { [weak self] kind, from, to, target in
      self?.recordTouch(kind: kind, from: from, to: to, target: target)
    }
    ScreenTracker.shared.onScreen = { [weak self] name in self?.setScreen(name) }

    if config.recordNetwork { startNetworkCapture() }
    if config.recordCrashes { startCrashCapture() }
    if config.recordHangs { startHangDetection() }
    if config.recordPerformance { startPerformance() }
    if config.live { startLive() }

    observeLifecycle()
    emitMeta()
    if config.frameSource == .window {
      scheduleFrames()
      captureFrame(force: true)
    }
  }

  func stop() {
    teardown()
    if config.frameSource == .window { captureFrame(force: true) }
    transport.stop()
  }

  /// Stops without sending what is still buffered (the user opted out).
  func discard() {
    teardown()
    transport.discard()
  }

  private func teardown() {
    live?.stop()
    live = nil
    NetworkCapturingProtocol.onRequest = nil
    URLProtocol.unregisterClass(NetworkCapturingProtocol.self)
    CrashCapture.uninstall()
    hangDetector?.stop()
    hangDetector = nil
    performance?.stop()
    performance = nil
    frameTimer?.invalidate()
    frameTimer = nil
    TouchTracker.shared.onTouch = nil
    ScreenTracker.shared.onScreen = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
  }

  func identify(userId: String, traits: [String: Any]?) {
    self.userId = userId
    self.traits = traits
    updateCrashContext()
  }

  func track(_ name: String, properties: [String: Any]) {
    transport.enqueue(ReplayEvent(
      type: .custom,
      timestamp: Clock.nowMs(),
      data: ["tag": name, "payload": properties]
    ))
  }

  func recordVital(_ metric: String, value: Double) {
    plugin(PluginName.webVitals, ["metric": metric, "value": value])
  }

  func log(_ message: String, level: String) {
    plugin(PluginName.console, ["level": level, "args": [message]])
  }

  func setScreen(_ name: String) {
    performance?.firstScreenAppeared()
    guard name != currentScreen else { return }
    currentScreen = name
    updateCrashContext()
    transport.enqueue(ReplayEvent(
      type: .nativeInteraction,
      timestamp: Clock.nowMs(),
      data: ["kind": InteractionKind.screenChange.rawValue, "screen": name]
    ))
    // The journey is built from Meta events, the same as web navigations.
    emitMeta()
    live?.navigated(to: name)
    // A new screen always deserves a frame, even if the pixels somehow hash the
    // same as the last one.
    capturer.invalidate()
    if config.frameSource == .window { captureFrame(force: true) }
  }

  /// Announces the visitor on the Live screen and streams to a watching
  /// operator. Recording does not depend on it: if the socket never connects,
  /// the session still uploads normally.
  private func startLive() {
    let channel = LiveChannel(
      config: config,
      sessionId: sessionId,
      identity: { [weak self] in
        var out: [String: Any] = ["anonymousId": self?.anonymousId ?? ""]
        if let userId = self?.userId { out["userId"] = userId }
        if let email = self?.traits?["email"] as? String { out["email"] = email }
        return out
      },
      meta: {
        let d = DeviceProbe.info()
        return [
          "browser": d.browser,
          "os": "\(d.os) \(d.osVersion)",
          "deviceType": d.deviceType,
          "platform": "ios",
        ]
      }
    )
    channel.onWatchStart = { [weak self] in
      // Send something immediately — an operator who just clicked "watch"
      // shouldn't stare at black until the visitor happens to move.
      self?.capturer.invalidate()
      if self?.config.frameSource == .window { self?.captureFrame(force: true) }
    }
    channel.start()
    live = channel
  }

  // ── auxiliary telemetry ──

  /// Network, crashes, hangs and performance ride the same Plugin channels the
  /// browser SDK uses, so the DevTools panel, Error Inbox and frustration score
  /// need no mobile case.
  private func plugin(_ name: String, _ payload: [String: Any], at timestamp: Int64 = Clock.nowMs()) {
    transport.enqueue(ReplayEvent(type: .plugin, timestamp: timestamp, data: ["plugin": name, "payload": payload]))
  }

  private func startNetworkCapture() {
    NetworkCapturingProtocol.onRequest = { [weak self] method, url, status, durationMs, error in
      var payload: [String: Any] = [
        "type": "fetch",
        "method": method,
        "url": url,
        "status": status,
        "durationMs": durationMs,
      ]
      if let error { payload["error"] = error }
      self?.plugin(PluginName.network, payload)
    }
    URLProtocol.registerClass(NetworkCapturingProtocol.self)
  }

  private func startCrashCapture() {
    CrashCapture.onException = { [weak self] in
      // The crash itself is reported on the next launch; what can still be
      // done now is to push the frames that show what led up to it.
      self?.transport.flush()
      Thread.sleep(forTimeInterval: 0.4)
    }
    CrashCapture.install()
    updateCrashContext()
  }

  private func updateCrashContext() {
    guard config.recordCrashes else { return }
    var context: [String: Any] = [
      "sessionId": sessionId,
      "seq": seq,
      "screen": String(currentScreen.prefix(120)),
      "entry": String(entryScreen.prefix(120)),
      "appVersion": DeviceProbe.info().browserVersion,
    ]
    if let userId { context["userId"] = String(userId.prefix(200)) }
    if let release = config.releaseVersion { context["release"] = release }
    CrashCapture.setContext(context)
  }

  /// Files the previous launch's crash under the session it ended, at the
  /// moment it happened, so the replay ends with it.
  private func sendCrashReport(_ report: CrashReport) {
    let stack = report.stack { address, image in Symbolicator.symbol(at: address, in: image) }
    let ctx = report.context
    let crashedSession = (ctx["sessionId"] as? String) ?? sessionId
    let crashedSeq = (ctx["seq"] as? Int) ?? 0
    let screen = (ctx["screen"] as? String) ?? currentScreen
    let event = ReplayEvent(
      type: .plugin,
      timestamp: report.timeMs > 0 ? report.timeMs : Clock.nowMs(),
      data: ["plugin": PluginName.error,
             "payload": ["kind": report.kind, "message": report.message, "stack": stack]]
    )
    var batch = batch(events: [event], seq: Self.crashReportSeqBase + crashedSeq)
    batch.sessionId = crashedSession
    batch.userId = (ctx["userId"] as? String) ?? userId
    batch.entryScreen = (ctx["entry"] as? String) ?? screen
    batch.currentScreen = screen
    if let release = ctx["release"] as? String { batch.releaseVersion = release }
    Log.debug("sending crash from previous launch: \(report.message)")
    transport.enqueueBatch(batch.json)
  }

  private func startHangDetection() {
    let detector = HangDetector(thresholdMs: config.appHangThresholdMs) { [weak self] durationMs, stack in
      let seconds = String(format: "%.1f", Double(durationMs) / 1000)
      self?.plugin(PluginName.error, [
        "kind": "hang",
        "message": "App hang: main thread blocked for \(seconds) s",
        "stack": stack,
        "durationMs": durationMs,
      ])
    }
    detector.start()
    hangDetector = detector
  }

  private func startPerformance() {
    let monitor = PerformanceMonitor(measureFrames: config.frameSource == .window)
    monitor.onSample = { [weak self] fps, memoryMB in
      var payload: [String: Any] = ["sample": true]
      if let fps { payload["fps"] = fps }
      if let memoryMB { payload["memoryMB"] = memoryMB }
      self?.plugin(PluginName.performance, payload)
    }
    monitor.onVital = { [weak self] metric, value in
      self?.plugin(PluginName.webVitals, ["metric": metric, "value": value])
    }
    monitor.start()
    performance = monitor
  }

  // ── capture ──

  private func scheduleFrames() {
    let interval = Double(config.minFrameIntervalMs) / 1000
    let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
      self?.captureFrame(force: false)
    }
    // .common so capture keeps running while a list is being scrolled — which
    // is exactly when the screen is changing most.
    RunLoop.main.add(timer, forMode: .common)
    frameTimer = timer
  }

  /// Rendering a view hierarchy is main-thread work by definition, so the whole
  /// capture hops there rather than half of it.
  private func captureFrame(force: Bool) {
    guard config.frameSource == .window else { return }
    Task { @MainActor [weak self] in
      guard let self else { return }
      let now = Date().timeIntervalSince1970
      let sinceLast = (now - self.lastFrameAt) * 1000
      let due = sinceLast >= Double(self.config.maxFrameIntervalMs)
      guard let frame = self.capturer.capture(force: force || due) else { return }
      self.lastFrameAt = now
      self.emitFrame(frame)
    }
  }

  /// A frame from an engine that renders and masks its own pixels (Flutter).
  func submitExternalFrame(rgba: Data, width: Int, height: Int) {
    guard config.frameSource == .external else { return }
    let now = Date().timeIntervalSince1970
    let due = (now - lastFrameAt) * 1000 >= Double(config.maxFrameIntervalMs)
    guard let frame = capturer.encodeExternal(rgba: rgba, width: width, height: height, force: due) else { return }
    lastFrameAt = now
    emitFrame(frame)
  }

  private func emitFrame(_ frame: FrameCapturer.Frame) {
    Log.debug("frame \(frame.width)x\(frame.height) (\(frame.dataURI.count / 1024) KB encoded)")
    let event = ReplayEvent(
      type: .nativeFrame,
      timestamp: Clock.nowMs(),
      data: [
        "image": frame.dataURI,
        "width": frame.width,
        "height": frame.height,
        "screen": currentScreen,
      ]
    )
    transport.enqueue(event)
    live?.feed(event)
  }

  private func recordTouch(kind: InteractionKind, from: CGPoint, to: CGPoint?, target: String?) {
    var data: [String: Any] = [
      "kind": kind.rawValue,
      "x": Int(from.x),
      "y": Int(from.y),
    ]
    if let to { data["toX"] = Int(to.x); data["toY"] = Int(to.y) }
    if let target { data["target"] = target }
    let event = ReplayEvent(type: .nativeInteraction, timestamp: Clock.nowMs(), data: data)
    transport.enqueue(event)
    live?.feed(event)
    // Capture right after the touch so the replay shows what it produced.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
      self?.captureFrame(force: false)
    }
  }

  /// Meta carries the current screen + viewport, so the player sizes its stage
  /// and the journey gets a step — the same event the web recorder emits on
  /// navigation.
  private func emitMeta() {
    let screen = DeviceProbe.screen()
    transport.enqueue(ReplayEvent(
      type: .meta,
      timestamp: Clock.nowMs(),
      data: [
        "href": EventBatch.screenURL(currentScreen),
        "width": screen.width,
        "height": screen.height,
      ]
    ))
  }

  // ── lifecycle ──

  private func observeLifecycle() {
    let center = NotificationCenter.default
    observers.append(center.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // Backgrounding can be the last thing that happens to the app, so take a
      // final frame and push everything now rather than on the next tick.
      self?.hangDetector?.setPaused(true)
      self?.performance?.setActive(false)
      self?.captureFrame(force: true)
      self?.transport.flush()
    })
    observers.append(center.addObserver(
      forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.hangDetector?.setPaused(false)
      self?.performance?.setActive(true)
      self?.capturer.invalidate()
      self?.captureFrame(force: true)
    })
    observers.append(center.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { [weak self] _ in
      let mb = ProcessProbe.footprintMB().map { String(format: " (footprint %.0f MB)", $0) } ?? ""
      self?.log("Memory warning\(mb)", level: "warn")
    })
  }

  private func batch(events: [ReplayEvent], seq: Int) -> EventBatch {
    let screen = DeviceProbe.screen()
    return EventBatch(
      projectId: config.projectId,
      sessionId: sessionId,
      seq: seq,
      anonymousId: anonymousId,
      userId: userId,
      userTraits: traits,
      events: events,
      entryScreen: entryScreen,
      currentScreen: currentScreen,
      device: DeviceProbe.info(),
      screen: screen,
      language: Locale.preferredLanguages.first ?? "en",
      timezone: TimeZone.current.identifier,
      environment: config.environment,
      releaseVersion: config.releaseVersion,
      sdkVersion: ReplayOps.sdkVersion
    )
  }
}

#endif
