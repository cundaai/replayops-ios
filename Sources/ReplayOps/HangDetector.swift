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
  private var thread: Thread?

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
    let t = Thread { [weak self] in self?.loop() }
    t.name = "ai.replayops.hang-watchdog"
    t.qualityOfService = .utility
    t.start()
    thread = t
  }

  func stop() {
    lock.lock(); running = false; lock.unlock()
  }

  /// A backgrounded app's main thread may legitimately sit idle or be
  /// suspended; neither is a hang the user saw.
  func setPaused(_ value: Bool) {
    lock.lock(); paused = value; lock.unlock()
  }

  private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
  private var isPaused: Bool { lock.lock(); defer { lock.unlock() }; return paused }

  private func loop() {
    while isRunning {
      let answered = Flag()
      DispatchQueue.main.async { answered.set() }

      // Measured by the clock, not by counting ticks: under load a 100 ms
      // sleep takes longer, and counting would under-report the hang.
      var blockedMs = 0.0
      var stack: String?
      var last = Date()
      while isRunning, !answered.isSet {
        Thread.sleep(forTimeInterval: Double(Self.tickMs) / 1000)
        let now = Date()
        let slept = now.timeIntervalSince(last) * 1000
        last = now
        // A tick that took far longer than asked means the whole process was
        // suspended (backgrounded, debugger): that time is not a hang.
        if slept > Double(Self.tickMs * 10) || isPaused { blockedMs = 0; stack = nil; continue }
        blockedMs += slept
        if stack == nil, blockedMs >= Double(thresholdMs) {
          stack = Self.sampleMainThread()
        }
      }
      if let stack, blockedMs >= Double(thresholdMs), !isPaused {
        onHang(Int(blockedMs.rounded()), stack)
      }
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
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
  }
}
