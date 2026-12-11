import Foundation

/// Opt-in diagnostics for whoever is integrating the SDK. Silent by default:
/// a recorder that chatters in a customer's console is a bug, but "nothing is
/// showing up in my dashboard" is impossible to answer without this.
enum Log {
  static var enabled = false

  static func debug(_ message: @autoclosure () -> String) {
    guard enabled else { return }
    NSLog("[ReplayOps] %@", message())
  }
}
