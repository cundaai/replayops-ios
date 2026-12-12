import Foundation

/// How the app last stood, kept on disk so the next launch can tell how it
/// ended.
struct AppStanding: Codable, Equatable {
  /// On screen (active) when last written.
  var foreground: Bool
  /// `applicationWillTerminate` ran: the system or the user ended it normally.
  var terminated: Bool
  var appVersion: String
  var osVersion: String
  /// Seconds since 1970 of the device's last boot: a reboot ends every app.
  var bootTime: Int
  /// Running under a debugger, where stopping the app is not a failure.
  var debugged: Bool
  /// The recording context (session, batch number, screen), to file a report.
  var context: [String: String]
  /// Memory footprint when last written, in MB.
  var footprintMB: Double?
}

/**
 Notices when iOS ended the app while it was on screen without a crash: the
 system's memory limit (a jetsam kill sends no signal, so no crash handler can
 see it) or the watchdog killing an app that stopped answering. iOS gives an
 app no record of either, so the next launch reasons it out, the way Sentry's
 "watchdog terminations" do: the app was in the foreground, it did not crash,
 it was not terminated normally, and nothing else explains it (an update of
 the app or of iOS, a reboot, a debugger).
 */
enum TerminationWatch {
  static var url: URL? { Storage.directory?.appendingPathComponent("standing.json") }

  /// Whether the previous launch ended the unexplained way.
  static func endedUnexpectedly(previous: AppStanding?, now: AppStanding, hadCrash: Bool) -> Bool {
    guard let p = previous, !hadCrash else { return false }
    return p.foreground && !p.terminated && !p.debugged
      && p.appVersion == now.appVersion && p.osVersion == now.osVersion && p.bootTime == now.bootTime
  }

  static func read() -> AppStanding? {
    guard let url, let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(AppStanding.self, from: data)
  }

  static func write(_ standing: AppStanding) {
    guard let url, let data = try? JSONEncoder().encode(standing) else { return }
    try? data.write(to: url, options: .atomic)
  }

  static func bootTime() -> Int {
    var tv = timeval()
    var size = MemoryLayout<timeval>.size
    var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
    guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
    return tv.tv_sec
  }

  static func underDebugger() -> Bool {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.size
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return false }
    return (info.kp_proc.p_flag & P_TRACED) != 0
  }
}
