#if canImport(UIKit)
import UIKit

/// Owns one recording: what to capture, when, and how it reaches the collector.
final class SessionRecorder {
  let sessionId = UUID().uuidString
  private let config: ReplayOpsConfig
  private let privacy: PrivacyRegistry
  private let capturer: FrameCapturer
  private let transport: Transport
  private let journal = Journal(directory: Storage.directory)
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
  /// Watchdogs for threads that beat on their own (Dart UI isolate, JS thread), by name.
  private var watchdogs: [String: ThreadWatchdog] = [:]
  private lazy var hangs = HangArbiter { [weak self] thread, durationMs, stack in
    self?.reportHang(thread: thread, durationMs: durationMs, stack: stack)
  }
  private let watchdogLock = NSLock()
  private var recording = false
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
    self.transport = Transport(config: config, journal: journal)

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
    let crashReport = CrashCapture.takePendingReport()
    if let crashReport { sendCrashReport(crashReport) }
    if config.recordCrashes { checkPreviousTermination(hadCrash: crashReport != nil) }
    recoverJournal()
    updateCrashContext()
    capturer.policy.fetch(config: config)
    transport.start()
    watchdogLock.lock(); recording = true; watchdogLock.unlock()

    TouchTracker.install()
    ScreenTracker.install()
    TouchTracker.shared.maskAllText = config.maskAllText
    TouchTracker.shared.onTouch = { [weak self] kind, from, to, target in
      self?.recordTouch(kind: kind, from: from, to: to, target: target)
    }
    if config.autoScreenNames {
      ScreenTracker.shared.onScreen = { [weak self] name in self?.setScreen(name) }
    }
    ScreenTracker.shared.onBack = { [weak self] in self?.recordMarker(.back, target: nil) }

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
    watchdogLock.lock()
    recording = false
    watchdogs.values.forEach { $0.stop() }
    watchdogs = [:]
    watchdogLock.unlock()
    performance?.stop()
    performance = nil
    frameTimer?.invalidate()
    frameTimer = nil
    TouchTracker.shared.onTouch = nil
    ScreenTracker.shared.onScreen = nil
    ScreenTracker.shared.onBack = nil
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
    channel.onChat = { text in ReplayOps.deliverLiveChat(text) }
    channel.start()
    live = channel
  }

  /// The user's reply to the operator during Live.
  func sendLiveChat(_ text: String) {
    live?.sendChat(text)
  }

  var liveChatEnabled: Bool { config.liveChat }

  // ── auxiliary telemetry ──

  /// Network, crashes, hangs and performance ride the same Plugin channels the
  /// browser SDK uses, so the DevTools panel, Error Inbox and frustration score
  /// need no mobile case.
  private func plugin(_ name: String, _ payload: [String: Any], at timestamp: Int64 = Clock.nowMs()) {
    transport.enqueue(ReplayEvent(type: .plugin, timestamp: timestamp, data: ["plugin": name, "payload": payload]))
  }

  private func startNetworkCapture() {
    NetworkCapturingProtocol.ownEndpoint = config.endpoint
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
    NetworkCapturingProtocol.hookSessionConfigurations()
  }

  private func startCrashCapture() {
    CrashCapture.onException = { [weak self] in
      // The crash itself is reported on the next launch; what can still be
      // done now is to push the frames that show what led up to it.
      self?.transport.flush()
      Thread.sleep(forTimeInterval: 0.4)
    }
    CrashCapture.install(managedRuntime: config.managedRuntime)
    updateCrashContext()
  }

  /// Context for a crash report or a leftover batch: who, where, which batch.
  private func updateCrashContext() {
    var context: [String: Any] = [
      "sessionId": sessionId,
      "seq": seq,
      "screen": String(currentScreen.prefix(120)),
      "entry": String(entryScreen.prefix(120)),
      "appVersion": DeviceProbe.info().browserVersion,
    ]
    if let userId { context["userId"] = String(userId.prefix(200)) }
    if let release = config.releaseVersion { context["release"] = release }
    journal?.context = context
    if config.recordCrashes {
      CrashCapture.setContext(context)
      standing.context = context.mapValues { "\($0)" }
      standing.footprintMB = ProcessProbe.footprintMB()
      TerminationWatch.write(standing)
    }
  }

  // ── terminations without a crash ──

  private lazy var standing = AppStanding(
    foreground: UIApplication.shared.applicationState == .active,
    terminated: false,
    appVersion: DeviceProbe.info().browserVersion,
    osVersion: DeviceProbe.info().osVersion,
    bootTime: TerminationWatch.bootTime(),
    debugged: TerminationWatch.underDebugger(),
    context: [:],
    footprintMB: nil
  )

  /// Files the previous launch under its session when iOS ended it on screen
  /// without a crash (memory limit, watchdog). See `TerminationWatch`.
  private func checkPreviousTermination(hadCrash: Bool) {
    let previous = TerminationWatch.read()
    let lastWritten = TerminationWatch.url.flatMap {
      try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date
    }
    defer { TerminationWatch.write(standing) }
    guard let previous, TerminationWatch.endedUnexpectedly(previous: previous, now: standing, hadCrash: hadCrash),
          let sessionIdBefore = previous.context["sessionId"] else { return }
    let mb = previous.footprintMB.map { String(format: " Memory in use when last seen: %.0f MB.", $0) } ?? ""
    let event = ReplayEvent(
      type: .plugin,
      timestamp: lastWritten.map { Int64($0.timeIntervalSince1970 * 1000) } ?? Clock.nowMs(),
      data: ["plugin": PluginName.error, "payload": [
        "kind": "oom",
        "message": "The app was ended on screen without a crash: most likely out of memory, or the watchdog after a hang.\(mb)",
        "stack": "",
      ] as [String: Any]]
    )
    var ctx: [String: Any] = previous.context
    ctx["sessionId"] = sessionIdBefore
    let seq = Int(previous.context["seq"] ?? "") ?? 0
    let batch = filedUnder(ctx, events: [event], seq: Self.crashReportSeqBase + seq)
    Log.debug("previous launch ended on screen without a crash")
    transport.enqueueBatch(batch.json)
  }

  /// Sends the batches earlier launches recorded but never sent: the seconds
  /// before a crash, the system ending the app, or the user swiping it away.
  /// Each goes under its own session and batch number.
  private func recoverJournal() {
    for orphan in journal?.takeOrphans() ?? [] {
      Log.debug("sending \(orphan.events.count) unsent events from an earlier launch")
      transport.enqueueBatch(filedUnder(orphan.context, events: orphan.events, seq: orphan.seq).json)
    }
  }

  /// A batch for the session described by `ctx` (an earlier launch), falling back to this one.
  private func filedUnder(_ ctx: [String: Any], events: [ReplayEvent], seq: Int) -> EventBatch {
    let screen = (ctx["screen"] as? String) ?? currentScreen
    var batch = batch(events: events, seq: seq)
    batch.sessionId = (ctx["sessionId"] as? String) ?? sessionId
    batch.userId = (ctx["userId"] as? String) ?? userId
    batch.entryScreen = (ctx["entry"] as? String) ?? screen
    batch.currentScreen = screen
    if let release = ctx["release"] as? String { batch.releaseVersion = release }
    return batch
  }

  /// Files the previous launch's crash under the session it ended, at the
  /// moment it happened, so the replay ends with it.
  private func sendCrashReport(_ report: CrashReport) {
    let stack = report.stack { address, image in Symbolicator.symbol(at: address, in: image) }
    let ctx = report.context
    let crashedSeq = (ctx["seq"] as? Int) ?? 0
    let event = ReplayEvent(
      type: .plugin,
      timestamp: report.timeMs > 0 ? report.timeMs : Clock.nowMs(),
      data: ["plugin": PluginName.error,
             "payload": ["kind": report.kind, "message": report.message, "stack": stack]]
    )
    let batch = filedUnder(ctx, events: [event], seq: Self.crashReportSeqBase + crashedSeq)
    Log.debug("sending crash from previous launch: \(report.message)")
    transport.enqueueBatch(batch.json)
  }

  private func startHangDetection() {
    let detector = HangDetector(thresholdMs: config.appHangThresholdMs) { [weak self] durationMs, stack in
      self?.hangs.submit(thread: HangArbiter.mainThread, endMs: Clock.nowMs(), durationMs: durationMs, stack: stack)
    }
    // iOS may launch the app ahead of time and suspend it: no hang until it is on screen.
    if UIApplication.shared.applicationState == .background { detector.setPaused(true) }
    detector.start()
    hangDetector = detector
  }

  func heartbeat(thread: String) {
    guard config.recordHangs else { return }
    let name = String(thread.prefix(60))
    watchdogLock.lock()
    guard recording else { watchdogLock.unlock(); return }
    let watchdog = watchdogs[name] ?? {
      let w = ThreadWatchdog(thresholdMs: config.appHangThresholdMs) { [weak self] ms in
        self?.hangs.submit(thread: name, endMs: Clock.nowMs(), durationMs: ms, stack: "")
      }
      w.start()
      watchdogs[name] = w
      return w
    }()
    watchdogLock.unlock()
    watchdog.beat()
  }

  func pauseHeartbeat(thread: String) {
    watchdogLock.lock(); let w = watchdogs[String(thread.prefix(60))]; watchdogLock.unlock()
    w?.pause()
  }

  private func pauseWatchdogs() {
    watchdogLock.lock(); let all = Array(watchdogs.values); watchdogLock.unlock()
    all.forEach { $0.pause() }
  }

  private func reportHang(thread: String, durationMs: Int, stack: String) {
    let seconds = String(format: "%.1f", Double(durationMs) / 1000)
    plugin(PluginName.error, [
      "kind": "hang",
      "message": "App hang: \(thread.prefix(60)) blocked for \(seconds) s",
      "stack": stack,
      "durationMs": durationMs,
    ])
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

  /// An unchanged screen is sent again only to an operator watching live, whose
  /// picture may have been lost on the way; a recording needs it once.
  private func resendDue(_ now: TimeInterval) -> Bool {
    Self.resendDue(watching: live?.watching == true, sinceLastMs: (now - lastFrameAt) * 1000,
                   everyMs: config.maxFrameIntervalMs)
  }

  static func resendDue(watching: Bool, sinceLastMs: Double, everyMs: Int) -> Bool {
    watching && sinceLastMs >= Double(everyMs)
  }

  /// Rendering a view hierarchy is main-thread work by definition, so the whole
  /// capture hops there rather than half of it.
  private func captureFrame(force: Bool) {
    guard config.frameSource == .window else { return }
    Task { @MainActor [weak self] in
      let measured = self?.capturer.measure()
      try? await Task.sleep(nanoseconds: UInt64(FrameCapturer.lead * 1e9))
      guard let self else { return }
      // In the background the system hands out black pixels.
      if UIApplication.shared.applicationState == .background { return }
      let now = Date().timeIntervalSince1970
      let due = self.resendDue(now)
      guard let frame = self.capturer.capture(force: force || due, measured: measured) else { return }
      self.lastFrameAt = now
      self.emitFrame(frame)
    }
  }

  /// A frame from an engine that renders and masks its own pixels (Flutter).
  func submitExternalFrame(rgba: Data, width: Int, height: Int) {
    guard config.frameSource == .external else { return }
    let now = Date().timeIntervalSince1970
    let due = resendDue(now)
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

  private func setForeground(_ on: Bool) {
    guard config.recordCrashes, standing.foreground != on else { return }
    standing.foreground = on
    TerminationWatch.write(standing)
  }

  /// An error the app caught itself: filed with its stack, without ending anything.
  func captureError(message: String, stack: String) {
    plugin(PluginName.error, ["kind": "handled", "message": String(message.prefix(1000)), "stack": stack])
  }

  /// An interaction with no position: a text field gaining focus (only that
  /// it did, never what is typed) or going back. Read by the server to spot
  /// forms left unfinished.
  func recordMarker(_ kind: InteractionKind, target: String?) {
    var data: [String: Any] = ["kind": kind.rawValue]
    if let target { data["target"] = String(target.prefix(120)) }
    transport.enqueue(ReplayEvent(type: .nativeInteraction, timestamp: Clock.nowMs(), data: data))
  }

  private static func fieldName(_ view: Any?) -> String? {
    guard let view = view as? UIView else { return nil }
    if let id = view.accessibilityIdentifier, !id.isEmpty { return id }
    return String(describing: type(of: view))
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
    // The last look at the screen is taken on the way out: once the app is in
    // the background there is nothing left to draw.
    observers.append(center.addObserver(
      forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.captureFrame(force: false) })
    observers.append(center.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // Backgrounding can be the last thing that happens to the app, so push
      // everything now rather than on the next tick.
      self?.hangDetector?.setPaused(true)
      self?.pauseWatchdogs()
      self?.setForeground(false)
      self?.performance?.setActive(false)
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
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.hangDetector?.setPaused(false)
      self?.setForeground(true)
    })
    observers.append(center.addObserver(
      forName: UIApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self, self.config.recordCrashes else { return }
      self.standing.terminated = true
      TerminationWatch.write(self.standing)
    })
    // Text fields gaining focus (UITextField, UITextView, React Native's
    // TextInput, SwiftUI's TextField): only that one did, never the content.
    for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        self?.recordMarker(.keyboardInput, target: Self.fieldName(note.object))
      })
    }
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
