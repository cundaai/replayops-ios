#if canImport(UIKit)
import Foundation
import UIKit

/**
 Puts the session on the operator's Live screen and streams it while someone is
 watching.

 The wire protocol is the browser SDK's, unchanged — `hello`, `ping`, and `evt`
 frames over the collector's visitor socket — so a mobile visitor appears in the
 same list as a web one and no server-side special case exists.

 Frames are only sent **while an operator is actually watching**. Recording
 already uploads them in batches; streaming them continuously as well would
 double a visitor's data cost for something nobody is looking at.
 */
final class LiveChannel: NSObject, URLSessionWebSocketDelegate {
  private let config: ReplayOpsConfig
  private let sessionId: String
  private let identity: () -> [String: Any]
  private let meta: () -> [String: Any]

  private var socket: URLSessionWebSocketTask?
  private var session: URLSession?
  private var heartbeat: Timer?
  private var closed = false
  private var reconnectDelay: TimeInterval = 3

  /// Proves a reconnect comes from this same app instance — the collector
  /// refuses a session id that is already online unless the claim matches.
  private let claim = UUID().uuidString

  /// True while an operator is co-watching. Everything else is off the wire.
  private(set) var watching = false
  /// Called when watching starts, so the recorder can push a frame at once
  /// instead of leaving the operator on a blank screen until the next change.
  var onWatchStart: (() -> Void)?
  /// A chat message from the operator, on the main thread.
  var onChat: ((String) -> Void)?

  init(config: ReplayOpsConfig, sessionId: String,
       identity: @escaping () -> [String: Any], meta: @escaping () -> [String: Any]) {
    self.config = config
    self.sessionId = sessionId
    self.identity = identity
    self.meta = meta
    super.init()
  }

  func start() {
    connect()
  }

  func stop() {
    closed = true
    heartbeat?.invalidate()
    heartbeat = nil
    socket?.cancel(with: .goingAway, reason: nil)
    socket = nil
    watching = false
  }

  /// Forwards a recorded event to the watching operator. A no-op otherwise,
  /// which is what keeps an unwatched session free.
  func feed(_ event: ReplayEvent) {
    guard watching else { return }
    send(["t": "evt", "e": event.json])
  }

  /// Tells the Live list which screen the visitor is on.
  func navigated(to screen: String) {
    send(["t": "nav", "url": EventBatch.screenURL(screen)])
  }

  // ── connection ──

  private func connect() {
    guard !closed, socket == nil else { return }
    guard let url = Self.socketURL(endpoint: config.endpoint, apiKey: config.apiKey) else {
      Log.debug("live: endpoint \(config.endpoint) is not a URL")
      return
    }

    Log.debug("live connecting to \(url.host ?? "?")\(url.port.map { ":\($0)" } ?? "")\(url.path)")
    let s = URLSession(configuration: Self.sessionConfiguration(), delegate: self, delegateQueue: nil)
    let task = s.webSocketTask(with: url)
    session = s
    socket = task
    task.resume()
    receive()
  }

  /// The collector's visitor socket for an endpoint: same host, port and path
  /// prefix, `ws`/`wss` for `http`/`https`, the project key as `key`.
  static func socketURL(endpoint: String, apiKey: String) -> URL? {
    guard var components = URLComponents(string: endpoint.trimmedSlash + "/ws/live"),
          let scheme = components.scheme?.lowercased(), components.host != nil
    else { return nil }
    switch scheme {
    case "https", "wss": components.scheme = "wss"
    case "http", "ws": components.scheme = "ws"
    default: return nil
    }
    // `+` is legal in a query but reads as a space to the collector's parser.
    let key = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? apiKey
    components.percentEncodedQuery = "key=\(key)"
    return components.url
  }

  /// The Live socket's session. It must not carry the network recorder, which
  /// the swizzled `.default` factory adds: a recorder in front of the socket
  /// turns the upgrade into a plain request, so the handshake's 101 lands in
  /// the app's network log (key and all) and the socket drops at once with
  /// "The network connection was lost".
  static func sessionConfiguration() -> URLSessionConfiguration {
    NetworkCapturingProtocol.excluded(.default)
  }

  func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                  didOpenWithProtocol proto: String?) {
    reconnectDelay = 3
    Log.debug("live connected, announcing session \(sessionId)")
    send([
      "t": "hello",
      "sessionId": sessionId,
      "claim": claim,
      "url": EventBatch.screenURL(ScreenTracker.shared.current),
      "identity": identity(),
      "meta": meta(),
    ])
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.heartbeat = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
        self?.send(["t": "ping"])
      }
    }
  }

  func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                  didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
    Log.debug("live closed (code \(code.rawValue))")
    scheduleReconnect()
  }

  private func receive() {
    socket?.receive { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(let message):
        if case .string(let text) = message { self.handle(text) }
        self.receive()
      case .failure(let error):
        // Without this the channel fails silently: recording keeps working, so
        // the only symptom is a visitor missing from the operator's Live list.
        Log.debug("live receive failed: \(error.localizedDescription)")
        self.scheduleReconnect()
      }
    }
  }

  private func handle(_ text: String) {
    guard let data = text.data(using: .utf8),
          let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let t = msg["t"] as? String
    else { return }

    switch t {
    case "watch":
      watching = (msg["on"] as? Bool) ?? false
      Log.debug("operator \(watching ? "started" : "stopped") watching")
      if watching { onWatchStart?() }
    case "chat":
      guard let text = msg["text"] as? String, !text.isEmpty else { return }
      DispatchQueue.main.async { [weak self] in self?.onChat?(text) }
    default:
      // Remote control is web-only: a phone cannot be driven from outside the
      // app. Ignoring it keeps the socket alive rather than treating an unknown
      // message as an error.
      break
    }
  }

  /// The user's reply to the operator, shown in the operator's chat.
  func sendChat(_ text: String) {
    let trimmed = String(text.prefix(4_000))
    guard !trimmed.isEmpty else { return }
    send(["t": "chat", "text": trimmed])
  }

  /// Exposed for tests: what the channel does with one message from the collector.
  func handleForTest(_ text: String) { handle(text) }

  private func scheduleReconnect() {
    heartbeat?.invalidate()
    heartbeat = nil
    socket = nil
    watching = false
    guard !closed else { return }
    let delay = reconnectDelay
    // Back off so a collector that is down doesn't get hammered from every
    // device at once; recording is unaffected either way.
    reconnectDelay = min(reconnectDelay * 2, 60)
    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
  }

  private func send(_ payload: [String: Any]) {
    guard let socket, let data = try? JSONSerialization.data(withJSONObject: payload),
          let text = String(data: data, encoding: .utf8)
    else { return }
    socket.send(.string(text)) { error in
      if let error { Log.debug("live send failed: \(error.localizedDescription)") }
    }
  }
}
private extension CharacterSet {
  static let urlQueryValueAllowed: CharacterSet = {
    var set = CharacterSet.urlQueryAllowed
    set.remove(charactersIn: "+&=#")
    return set
  }()
}
#endif
