#if canImport(UIKit)
import Foundation

/**
 Records the app's HTTP traffic as the same Network plugin events the browser
 SDK emits, so the replay's DevTools panel, the Error Inbox and the frustration
 score treat a mobile request exactly like a web one.

 Implemented as a `URLProtocol`, which is the only hook that sees requests an
 app makes through the shared session without asking the app to change its
 networking code. It records and steps aside: the request is replayed onto a
 private session so behaviour, caching and TLS stay the app's own.

 Only method, URL, status and duration are captured — never bodies or headers.
 Those are where tokens and personal data live, and a mobile app can't offer the
 web SDK's per-request masking hooks.
 */
final class NetworkCapturingProtocol: URLProtocol, URLSessionDataDelegate {
  /**
   `URLProtocol.registerClass` reaches only `URLSession.shared`. Most apps
   build their own session (`URLSession(configuration: .default)`, Alamofire,
   an API client), whose configuration lists its own protocol classes and
   never sees a registered one. So the two factory methods every such
   configuration comes from, `.default` and `.ephemeral`, are wrapped to put
   this class first in the list, the design network debuggers such as
   Wormholy and netfox use. Background configurations are left alone: they do
   not run custom protocols.
   */
  static func hookSessionConfigurations() {
    guard !configurationsHooked else { return }
    configurationsHooked = true
    let meta: AnyClass = object_getClass(URLSessionConfiguration.self)!
    for (original, replacement) in [
      ("defaultSessionConfiguration", #selector(URLSessionConfiguration.ro_defaultSessionConfiguration)),
      ("ephemeralSessionConfiguration", #selector(URLSessionConfiguration.ro_ephemeralSessionConfiguration)),
    ] {
      guard let a = class_getClassMethod(meta, NSSelectorFromString(original)),
            let b = class_getClassMethod(meta, replacement) else { continue }
      method_exchangeImplementations(a, b)
    }
  }

  private static var configurationsHooked = false

  /// Puts this class first in a configuration's protocol list, once.
  static func adopt(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
    var classes = configuration.protocolClasses ?? []
    if !classes.contains(where: { $0 == NetworkCapturingProtocol.self }) {
      classes.insert(NetworkCapturingProtocol.self, at: 0)
      configuration.protocolClasses = classes
    }
    return configuration
  }

  /// Set while a recording is active; nil otherwise, which also disables capture.
  static var onRequest: ((_ method: String, _ url: String, _ status: Int, _ durationMs: Int, _ error: String?) -> Void)?

  private static let handledKey = "ReplayOpsHandled"
  private var session: URLSession?
  private var proxiedTask: URLSessionDataTask?
  private var startedAt = Date()
  private var response: URLResponse?

  /// The collector the SDK talks to (`config.endpoint`), set at start.
  /// Requests to it are the SDK's own and are never recorded.
  static var ownEndpoint: String?

  override class func canInit(with request: URLRequest) -> Bool {
    guard onRequest != nil, let url = request.url else { return false }
    // Only plain HTTP is proxied. A WebSocket handshake (ws/wss, the Live
    // channel or the app's own sockets) cannot be replayed as a data task.
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
    // The SDK's own uploads and Live socket must not be recorded: an upload
    // would describe the previous batch forever, and the socket's address
    // carries the project key.
    if isOwn(url) { return false }
    return URLProtocol.property(forKey: handledKey, in: request) == nil
  }

  static func isOwn(_ url: URL) -> Bool {
    if url.path.contains("/v1/collect") || url.path.hasSuffix("/ws/live") { return true }
    guard let own = ownEndpoint.flatMap(URL.init(string:)), let host = url.host, let ownHost = own.host
    else { return false }
    // `https://x` and `https://x:443` are the same collector.
    return host.caseInsensitiveCompare(ownHost) == .orderedSame && effectivePort(url) == effectivePort(own)
  }

  private static func effectivePort(_ url: URL) -> Int? {
    if let port = url.port { return port }
    switch url.scheme?.lowercased() {
    case "https", "wss": return 443
    case "http", "ws": return 80
    default: return nil
    }
  }

  /// The URL as it is recorded: query names stay, their values are masked.
  /// Values carry e-mail addresses, tokens and keys, and nothing says which.
  /// A `user:password@` in front of the host is dropped.
  static func redacted(_ url: String) -> String {
    guard var components = URLComponents(string: url) else {
      // Not a URL Foundation can read; the part before "?" is safe to show.
      return url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url
    }
    components.user = nil
    components.password = nil
    components.fragment = nil
    components.queryItems = components.queryItems?.map {
      URLQueryItem(name: $0.name, value: ($0.value ?? "").isEmpty ? $0.value : "***")
    }
    return components.string ?? url
  }

  /// A configuration for the SDK's own sessions, without this protocol even
  /// though the factories above add it.
  static func excluded(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
    configuration.protocolClasses = configuration.protocolClasses?.filter { $0 != NetworkCapturingProtocol.self }
    return configuration
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let mutable = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
    URLProtocol.setProperty(true, forKey: Self.handledKey, in: mutable)
    startedAt = Date()
    session = URLSession(configuration: Self.excluded(.default), delegate: self, delegateQueue: nil)
    proxiedTask = session?.dataTask(with: mutable as URLRequest)
    proxiedTask?.resume()
  }

  override func stopLoading() {
    proxiedTask?.cancel()
    session?.invalidateAndCancel()
  }

  func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                  completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    self.response = response
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    completionHandler(.allow)
  }

  func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    client?.urlProtocol(self, didLoad: data)
  }

  func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
    // status 0 means the request never got a response — no network, TLS
    // failure, timeout. On native that is always a real failure.
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    Self.onRequest?(
      request.httpMethod ?? "GET",
      Self.redacted(request.url?.absoluteString ?? ""),
      status,
      durationMs,
      error?.localizedDescription
    )
    if let error { client?.urlProtocol(self, didFailWithError: error) } else { client?.urlProtocolDidFinishLoading(self) }
    session?.finishTasksAndInvalidate()
  }
}
extension URLSessionConfiguration {
  // Swizzled: each call reaches the original factory.
  @objc class func ro_defaultSessionConfiguration() -> URLSessionConfiguration {
    NetworkCapturingProtocol.adopt(ro_defaultSessionConfiguration())
  }

  @objc class func ro_ephemeralSessionConfiguration() -> URLSessionConfiguration {
    NetworkCapturingProtocol.adopt(ro_ephemeralSessionConfiguration())
  }
}
#endif
