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

  override class func canInit(with request: URLRequest) -> Bool {
    guard onRequest != nil else { return false }
    // Our own upload must not be recorded — that would grow the next batch with
    // a description of the previous one, forever.
    if request.url?.path.contains("/v1/collect") == true { return false }
    return URLProtocol.property(forKey: handledKey, in: request) == nil
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let mutable = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
    URLProtocol.setProperty(true, forKey: Self.handledKey, in: mutable)
    startedAt = Date()
    session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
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
      request.url?.absoluteString ?? "",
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
