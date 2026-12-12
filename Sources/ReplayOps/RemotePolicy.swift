import Foundation

/// The privacy setting the project's organization chose in the ReplayOps panel
/// (Security → Privacy → mask what users type), read from `/v1/config` at start,
/// the same endpoint and the same rule as the web SDK: the panel's choice wins
/// over `ReplayOpsConfig.maskInputs`, so an admin can turn input masking on or
/// off without a new app release.
///
/// Until the answer arrives every text field is masked, whatever the code says,
/// so a slow network can only ever hide more, never show more. If the endpoint
/// cannot be reached, the app's own `maskInputs` applies. Secure (password)
/// fields and web views are not affected: they stay masked as configured.
final class RemotePolicy {
  private enum State { case pending, loaded(Bool), unavailable }

  private let lock = NSLock()
  private var state: State = .pending

  /// Whether text fields are masked right now.
  func maskInputs(configured: Bool) -> Bool {
    lock.lock(); defer { lock.unlock() }
    switch state {
    case .pending: return true
    case .loaded(let value): return value
    case .unavailable: return configured
    }
  }

  /// Applies a `/v1/config` response body. Exposed for tests.
  func apply(_ data: Data?) {
    let value = data
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
      .flatMap { $0["maskInputs"] as? Bool }
    lock.lock()
    state = value.map { .loaded($0) } ?? .unavailable
    lock.unlock()
  }

  func markUnavailable() {
    lock.lock(); state = .unavailable; lock.unlock()
  }

  /// Fetches the setting once. Never throws; gives up after a few seconds.
  func fetch(config: ReplayOpsConfig) {
    guard let url = URL(string: "\(config.endpoint.trimmedSlash)/v1/config") else { return markUnavailable() }
    var req = URLRequest(url: url, timeoutInterval: 4)
    req.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
    // Our own request: never in the app's network log.
    let session = URLSession(configuration: NetworkCapturingProtocol.excluded(.ephemeral))
    session.dataTask(with: req) { [weak self] data, response, _ in
      let ok = ((response as? HTTPURLResponse)?.statusCode ?? 0) == 200
      if ok { self?.apply(data) } else { self?.markUnavailable() }
      Log.debug("policy ok=\(ok) maskInputs=\(self?.maskInputs(configured: config.maskInputs) ?? config.maskInputs)")
      session.finishTasksAndInvalidate()
    }.resume()
  }
}
