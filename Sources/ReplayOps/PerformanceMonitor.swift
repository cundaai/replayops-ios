import Foundation

/// Frame pacing rules, kept apart from CADisplayLink so they can be tested.
///
/// A frame is *slow* when it took noticeably longer than the display's own
/// frame duration (the user sees a stutter) and *frozen* past 700 ms (the app
/// looks stuck). These are the thresholds Android vitals uses, which Sentry
/// and Firebase also report, so the numbers compare with what teams know.
struct FrameStats {
  static let frozenSeconds = 0.7
  /// A gap this long is the app being inactive (display link paused), not a frame.
  static let ignoreSeconds = 5.0

  private(set) var total = 0
  private(set) var slow = 0
  private(set) var frozen = 0
  private(set) var windowFrames = 0

  mutating func record(delta: Double, expected: Double) {
    guard delta > 0, delta < Self.ignoreSeconds else { return }
    total += 1
    windowFrames += 1
    if delta >= Self.frozenSeconds {
      frozen += 1
    } else if expected > 0, delta > expected * 1.5 {
      slow += 1
    }
  }

  /// Frames counted since the last call, for an fps sample.
  mutating func takeWindow() -> Int {
    defer { windowFrames = 0 }
    return windowFrames
  }

  /// Share of frames that were slow or frozen, in percent, one decimal.
  var slowPercent: Double {
    guard total > 0 else { return 0 }
    return (Double(slow + frozen) / Double(total) * 1000).rounded() / 10
  }
}

/// Process facts the performance monitor reads.
enum ProcessProbe {
  /// When the process was created, from the kernel. This is what "launch time"
  /// starts from: everything before `main` (dyld, static initialisers) counts.
  static func startDate() -> Date? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return nil }
    let tv = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
  }

  /// iOS may launch an app ahead of use ("prewarming") and leave it waiting;
  /// measuring from process start then reports minutes of launch time that no
  /// user sat through.
  static var isPrewarmed: Bool {
    ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"
  }

  /// Memory the system charges the app for (what jetsam kills on), in MB.
  static func footprintMB() -> Double? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard kr == KERN_SUCCESS else { return nil }
    return (Double(info.phys_footprint) / 1_048_576 * 10).rounded() / 10
  }

  /// Launch duration in ms, or nil when it can't be trusted.
  static func launchDurationMs(processStart: Date?, firstScreen: Date, prewarmed: Bool) -> Int? {
    guard !prewarmed, let processStart else { return nil }
    let ms = firstScreen.timeIntervalSince(processStart) * 1000
    // Over 30 s is not a launch anyone watched: the SDK started late, or the
    // first screen appeared after a long background wait.
    guard ms > 0, ms < 30_000 else { return nil }
    return Int(ms)
  }
}

#if canImport(UIKit)
import UIKit

/**
 Samples how smooth and how heavy the app is, as the same Performance and
 vitals events the browser SDK sends, so the replay's performance panel shows a
 mobile session the way it shows a web one:

 - every 2 s: frames per second and memory footprint;
 - as they change: slow-frame share, frozen-frame count, and launch time.
 */
final class PerformanceMonitor {
  var onSample: ((_ fps: Int?, _ memoryMB: Double?) -> Void)?
  var onVital: ((_ metric: String, _ value: Double) -> Void)?

  private var link: CADisplayLink?
  private var sampleTimer: Timer?
  private var stats = FrameStats()
  private var lastTimestamp: CFTimeInterval = 0
  private var windowStart = Date()
  private var reported: [String: Double] = [:]
  private let processStart = ProcessProbe.startDate()
  private var launchReported = false
  /// False when another engine draws the frames (Flutter): this thread's
  /// display link says nothing about them, and the engine reports its own.
  private let measureFrames: Bool

  init(measureFrames: Bool = true) {
    self.measureFrames = measureFrames
  }

  func start() {
    if measureFrames {
      let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
      l.add(to: .main, forMode: .common)
      link = l
    }
    let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
    RunLoop.main.add(t, forMode: .common)
    sampleTimer = t
  }

  func stop() {
    link?.invalidate()
    link = nil
    sampleTimer?.invalidate()
    sampleTimer = nil
  }

  /// Display links keep the CPU waking at the refresh rate; there is nothing to
  /// measure while the app is in the background.
  func setActive(_ active: Bool) {
    link?.isPaused = !active
    lastTimestamp = 0
    windowStart = Date()
    _ = stats.takeWindow()
    if !active { reportVitals() }
  }

  /// The first screen of a cold launch is on view: launch is over.
  func firstScreenAppeared() {
    guard !launchReported else { return }
    launchReported = true
    if let ms = ProcessProbe.launchDurationMs(processStart: processStart, firstScreen: Date(),
                                              prewarmed: ProcessProbe.isPrewarmed) {
      emitVital("APP_START", Double(ms))
    }
  }

  @objc private func tick(_ link: CADisplayLink) {
    defer { lastTimestamp = link.timestamp }
    guard lastTimestamp > 0 else { return }
    let expected = link.targetTimestamp - link.timestamp
    stats.record(delta: link.timestamp - lastTimestamp, expected: expected)
  }

  private func sample() {
    let elapsed = Date().timeIntervalSince(windowStart)
    windowStart = Date()
    let frames = stats.takeWindow()
    guard elapsed > 0.5 else { return }
    if let link {
      guard !link.isPaused else { return }
      onSample?(Int((Double(frames) / elapsed).rounded()), ProcessProbe.footprintMB())
      reportVitals()
    } else {
      onSample?(nil, ProcessProbe.footprintMB())
    }
  }

  private func reportVitals() {
    guard stats.total > 0 else { return }
    emitVital("SLOW_FRAMES", stats.slowPercent)
    emitVital("FROZEN_FRAMES", Double(stats.frozen))
  }

  /// Only changes go on the wire; the player keeps the latest value per metric.
  private func emitVital(_ metric: String, _ value: Double) {
    guard reported[metric] != value else { return }
    reported[metric] = value
    onVital?(metric, value)
  }
}
#endif
