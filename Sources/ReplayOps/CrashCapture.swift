import Foundation
#if canImport(ReplayOpsCrash)
@_implementationOnly import ReplayOpsCrash // Swift Package Manager: a separate C target, kept out of the public interface
#endif

/**
 Records crashes so that a session which ends in one says so.

 Two kinds of crash reach an iOS app, and the old exception-only handler saw
 just the first:

 - an uncaught Objective-C `NSException` (a bad index into an `NSArray`, an
   unrecognised selector), which ends in `abort()`;
 - a signal: Swift runtime failures (force-unwrapping nil, an out-of-range
   index, `fatalError`) trap with SIGTRAP, and memory errors arrive as SIGSEGV
   or SIGBUS. Most Swift crashes are this kind.

 The signal handler is C (`ReplayOpsCrash`) because nothing else is safe in a
 crashing process. It writes a small report to disk; the next launch reads it,
 symbolicates it, and sends it to the session that crashed. The exception
 handler only leaves the exception's name, reason and stack where the signal
 handler will find them, so one crash produces one report.
 */
enum CrashCapture {
  private static var previousHandler: (@convention(c) (NSException) -> Void)?
  /// Pushes the frames recorded so far while the app is still able to.
  static var onException: (() -> Void)?

  /// A runtime above ours (.NET) already said what went wrong. The NSException
  /// it may raise on the way down only repeats that with our own frames.
  private static var noted = false

  /// The words and stack the crash report about to be written should carry.
  static func note(message: String, stack: String) {
    noted = true
    ro_crash_set_reason("\(message)\n\(stack)")
    onException?()
  }

  static var reportURL: URL? { Storage.directory?.appendingPathComponent("crash.pending") }

  static func install(managedRuntime: Bool = false) {
    ro_crash_set_runtime_first(managedRuntime ? 1 : 0)
    if let path = reportURL?.path { _ = ro_crash_install(path) }
    // Keep whatever the app (or another SDK) already installed: replacing it
    // silently would break their crash reporting.
    previousHandler = NSGetUncaughtExceptionHandler()
    NSSetUncaughtExceptionHandler { exception in
      let head = "\(exception.name.rawValue): \(exception.reason ?? "")"
      let stack = exception.callStackSymbols.prefix(60).joined(separator: "\n")
      if !CrashCapture.noted { ro_crash_set_reason("\(head)\n\(stack)") }
      CrashCapture.onException?()
      CrashCapture.previousHandler?(exception)
    }
  }

  static func uninstall() {
    ro_crash_uninstall()
    NSSetUncaughtExceptionHandler(previousHandler)
    onException = nil
  }

  /// What a report needs to be filed under the session that crashed. Updated
  /// whenever it changes; the handler copies it into the report verbatim.
  static func setContext(_ context: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: context),
          let text = String(data: data, encoding: .utf8) else { return }
    ro_crash_set_context(text)
  }

  /// The report left by a crash in an earlier launch, if any. Removed from
  /// disk as it is read: it is handed to the transport's outbox, which keeps
  /// it until the collector has it.
  static func takePendingReport() -> CrashReport? {
    guard let url = reportURL, let data = try? Data(contentsOf: url) else { return nil }
    try? FileManager.default.removeItem(at: url)
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    return CrashReport.parse(text)
  }
}
