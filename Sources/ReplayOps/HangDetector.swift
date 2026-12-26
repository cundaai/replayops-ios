import Foundation
#if canImport(ReplayOpsCrash)
@_implementationOnly import ReplayOpsCrash // Swift Package Manager: a separate C target, kept out of the public interface
#endif

/**
 Notices when the main thread stops answering: the app is on screen but frozen,
 every tap ignored. iOS gives no callback for this (and kills an app stuck long
 enough without a crash report), so a watchdog thread pings the main queue and
 counts how long the answer takes, the approach Sentry and Firebase use.

 When the main thread has been silent past the threshold, the watchdog samples
 its stack once, which is the part a developer needs: *where* it was stuck.
 The hang is reported when the main thread recovers, with how long it lasted.
 */
final class HangDetector {
  private let thresholdMs: Int
  private let onHang: (_ durationMs: Int, _ stack: String) -> Void
  private let lock = NSLock()
  private var running = false
  private var paused = false
  /// Counts pauses, so a tick that slept through one is known even when the
  /// app is already back on screen by the time it wakes.
  private var pauses = 0
  private var thread: Thread?
  private var runLoopObserver: CFRunLoopObserver?
  /// Since when the main thread has been on one piece of work; nil while it waits.
  private var busySince: TimeInterval?

  /// Watchdog tick. Small enough that a hang's length is measured to ~0.1 s.
  static let tickMs = 100

  init(thresholdMs: Int, onHang: @escaping (_ durationMs: Int, _ stack: String) -> Void) {
    self.thresholdMs = max(250, thresholdMs)
    self.onHang = onHang
  }

  /// Must be called on the main thread: that is the thread it learns to sample.
  func start() {
    ro_capture_main_thread()
    lock.lock()
    guard !running else { lock.unlock(); return }
    running = true
    lock.unlock()
    watchRunLoop()
    let t = Thread { [weak self] in self?.loop() }
    t.name = "ai.replayops.hang-watchdog"
    // Ten short looks a second. At a lower priority a busy device, the very
    // moment hangs happen, does not schedule it until the hang is over.
    t.qualityOfService = .userInteractive
    t.start()
    thread = t
  }

  func stop() {
    lock.lock(); running = false; let observer = runLoopObserver; runLoopObserver = nil; lock.unlock()
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
  }

  /// Notes when the main thread takes up a piece of work and when it goes back
  /// to waiting. A hang then counts from the moment the work began, not from
  /// the watchdog's next look, which on a busy device comes much later.
  private func watchRunLoop() {
    let watched: CFRunLoopActivity = [.beforeTimers, .beforeSources, .afterWaiting, .beforeWaiting, .exit]
    let observer = CFRunLoopObserverCreateWithHandler(nil, watched.rawValue, true, 0) { [weak self] _, activity in
      guard let self else { return }
      self.lock.lock()
      self.busySince = activity == .beforeWaiting ? nil : Self.now()
      self.lock.unlock()
    }
    // Started from the main thread, which is at work right now: a launch that
    // blocks straight after this call is a hang too.
    lock.lock(); runLoopObserver = observer; busySince = Self.now(); lock.unlock()
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

  /// A backgrounded app's main thread may legitimately sit idle or be
  /// suspended; neither is a hang the user saw.
  func setPaused(_ value: Bool) {
    lock.lock(); paused = value; if value { pauses += 1 }; lock.unlock()
  }

  private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
  private var isPaused: Bool { lock.lock(); defer { lock.unlock() }; return paused }
  private var workBegan: TimeInterval? { lock.lock(); defer { lock.unlock() }; return busySince }
  private var pauseCount: Int { lock.lock(); defer { lock.unlock() }; return pauses }

  /// Stopped at a breakpoint the main thread is silent too.
  private static let isDebugged: Bool = {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    return sysctl(&mib, 4, &info, &size, nil, 0) == 0 && info.kp_proc.p_flag & P_TRACED != 0
  }()

  private func loop() {
    while isRunning {
      let answered = Flag()
      DispatchQueue.main.async { answered.set(Self.now()) }

      var last = Self.now()
      var since = min(last, workBegan ?? last)
      var stack: String?
      var pausesSeen = pauseCount
      while isRunning, answered.at == nil {
        Thread.sleep(forTimeInterval: Double(Self.tickMs) / 1000)
        let now = Self.now()
        let slept = now - last
        last = now
        // Off screen the process may be suspended, and at a breakpoint it is
        // stopped: neither is a hang. A slow tick otherwise is a busy device,
        // often the very cause of the hang, so it counts.
        if isPaused || pauseCount != pausesSeen || (Self.isDebugged && slept > Double(Self.tickMs) / 100) {
          pausesSeen = pauseCount
          since = now
          stack = nil
          continue
        }
        // Waiting for work with our ping not yet delivered: nothing is stuck,
        // the device is only slow to wake it.
        if workBegan == nil, answered.at == nil { since = now; continue }
        if stack == nil, answered.at == nil, (now - since) * 1000 >= Double(thresholdMs) {
          stack = Self.sampleMainThread()
        }
      }
      let ms = Int((((answered.at ?? last) - since) * 1000).rounded())
      // Without a stack when the hang ended before it could be sampled: that it
      // happened, and for how long, is still worth knowing.
      if ms >= thresholdMs, !isPaused, pauseCount == pausesSeen { onHang(ms, stack ?? "") }
      // Ping again soon: a long gap between pings would cut the start off the
      // next hang and under-report how long it lasted. A ping is one empty
      // block on the main queue.
      Thread.sleep(forTimeInterval: Double(Self.tickMs) / 1000)
    }
  }

  static func sampleMainThread() -> String {
    var frames = [UInt](repeating: 0, count: 64)
    let n = Int(ro_backtrace_main_thread(&frames, Int32(frames.count)))
    guard n > 0 else { return "" }
    return Symbolicator.stack(frames.prefix(n).map { UInt64($0) })
  }

  /// Set once from the main queue, read from the watchdog.
  private final class Flag {
    private let lock = NSLock()
    private var value: TimeInterval?
    func set(_ at: TimeInterval) { lock.lock(); value = at; lock.unlock() }
    var at: TimeInterval? { lock.lock(); defer { lock.unlock() }; return value }
  }
}
