import Foundation

/// Notices when a thread the SDK cannot watch itself stops running: the UI
/// isolate of Flutter, the JavaScript thread of React Native. Both run app
/// code on a thread of their own, so the main-thread `HangDetector` cannot see
/// a long synchronous loop there, although the app is just as frozen for the
/// user.
///
/// That thread sends a heartbeat every `beatMs` while the app is in the
/// foreground (`ReplayOps.heartbeat`). A beat arriving after a gap longer than
/// the threshold means the thread was blocked for that long, and is reported
/// with its length when the thread recovers, the same as a main-thread hang.
///
/// A gap is only a hang if the process itself kept running: a timer ticks
/// every 100 ms, and a tick far longer than asked (the app was suspended or
/// stopped in a debugger) starts the count over.
final class ThreadWatchdog {
  /// How often the watched thread is expected to beat.
  static let beatMs: Int64 = 250
  static let tickMs: Int64 = 100

  private let thresholdMs: Int64
  private let clock: () -> UInt64
  private let onHang: (Int) -> Void
  private let lock = NSLock()
  private var armed = false
  private var lastBeatNs: UInt64 = 0
  private var ticker: DispatchSourceTimer?
  private var lastTickNs: UInt64 = 0

  init(thresholdMs: Int, clock: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
       onHang: @escaping (Int) -> Void) {
    self.thresholdMs = max(250, Int64(thresholdMs))
    self.clock = clock
    self.onHang = onHang
  }

  deinit { ticker?.cancel() }

  func start() {
    lastTickNs = clock()
    let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "ai.replayops.thread-watchdog", qos: .utility))
    t.schedule(deadline: .now() + .milliseconds(Int(Self.tickMs)), repeating: .milliseconds(Int(Self.tickMs)))
    t.setEventHandler { [weak self] in self?.tick() }
    t.resume()
    ticker = t
  }

  func beat() {
    let now = clock()
    var hangMs: Int64 = 0
    lock.lock()
    if armed, now > lastBeatNs {
      let gapMs = Int64((now - lastBeatNs) / 1_000_000)
      if gapMs - Self.beatMs >= thresholdMs { hangMs = gapMs - Self.beatMs }
    }
    armed = true
    lastBeatNs = now
    lock.unlock()
    if hangMs > 0 { onHang(Int(hangMs)) }
  }

  /// The app left the foreground, or the thread stopped beating on purpose.
  func pause() {
    lock.lock(); armed = false; lock.unlock()
  }

  func stop() {
    ticker?.cancel()
    ticker = nil
    pause()
  }

  /// The process was suspended: the gap so far is not the thread's doing.
  func processResumed() {
    lock.lock(); lastBeatNs = clock(); lock.unlock()
  }

  private func tick() {
    let now = clock()
    if now > lastTickNs, Int64((now - lastTickNs) / 1_000_000) > Self.tickMs * 10 { processResumed() }
    lastTickNs = now
  }
}

/// Turns the reports of all hang watchdogs into one report per freeze. Since
/// Flutter 3.29 Dart runs on the platform's main thread by default, so a busy
/// Dart loop also blocks the main thread and both watchdogs see the same
/// freeze. Each report waits `windowMs`; reports whose spans overlap by at
/// least half are merged: the name of the more specific thread (the Dart UI
/// isolate, the JS thread) with the main thread's stack, the longest duration.
final class HangArbiter {
  static let mainThread = "main thread"

  private struct Report {
    let id: Int
    let thread: String
    let start: Int64
    let end: Int64
    let stack: String
  }

  private let windowMs: Int
  private let schedule: (_ delayMs: Int, _ block: @escaping () -> Void) -> Void
  private let emit: (_ thread: String, _ durationMs: Int, _ stack: String) -> Void
  private var waiting: [Report] = []
  private var nextId = 0
  private let lock = NSLock()

  init(windowMs: Int = 600,
       schedule: @escaping (_ delayMs: Int, _ block: @escaping () -> Void) -> Void = { delay, block in
         DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(delay), execute: block)
       },
       emit: @escaping (_ thread: String, _ durationMs: Int, _ stack: String) -> Void) {
    self.windowMs = windowMs
    self.schedule = schedule
    self.emit = emit
  }

  func submit(thread: String, endMs: Int64, durationMs: Int, stack: String) {
    lock.lock()
    let report = Report(id: nextId, thread: thread, start: endMs - Int64(durationMs), end: endMs, stack: stack)
    nextId += 1
    let joined = waiting.contains { Self.overlaps($0, report) }
    waiting.append(report)
    lock.unlock()
    if !joined { schedule(windowMs) { [weak self] in self?.settle(report) } }
  }

  private func settle(_ anchor: Report) {
    lock.lock()
    let group = waiting.filter { $0.id == anchor.id || Self.overlaps($0, anchor) }
    let ids = Set(group.map(\.id))
    waiting.removeAll { ids.contains($0.id) }
    lock.unlock()
    guard let first = group.first else { return }
    let named = group.first { $0.thread != Self.mainThread } ?? first
    let stack = group.first { !$0.stack.isEmpty }?.stack ?? ""
    emit(named.thread, Int(group.map { $0.end - $0.start }.max() ?? 0), stack)
  }

  private static func overlaps(_ a: Report, _ b: Report) -> Bool {
    let overlap = min(a.end, b.end) - max(a.start, b.start)
    return overlap > 0 && overlap * 2 >= min(a.end - a.start, b.end - b.start)
  }
}
