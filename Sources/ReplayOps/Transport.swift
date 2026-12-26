import Foundation

/// Where the SDK keeps what must survive the process: batches that could not be
/// sent yet and a crash report written by the signal handler.
enum Storage {
  static var directory: URL? = {
    guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    else { return nil }
    let dir = base.appendingPathComponent("ai.replayops", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // Recordings are not user documents: keep them out of iCloud/iTunes backups.
    var url = dir
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? url.setResourceValues(values)
    return dir
  }()

  /// Deletes everything the SDK stored on the device (used by opt-out).
  static func wipe() {
    guard let dir = directory else { return }
    try? FileManager.default.removeItem(at: dir)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
}

/// Batches waiting to be sent, one file each, oldest first. A batch lands here
/// when an upload fails, so a session recorded on the underground still
/// arrives once the phone is back online, even if the app was closed between.
final class Outbox {
  let directory: URL
  let maxFiles: Int
  let maxAgeMs: Int64
  private let clock: () -> Int64
  /// Failed attempts per file in this process, for backing off.
  private var attempts: [String: (count: Int, lastMs: Int64)] = [:]
  private let lock = NSLock()

  init?(directory: URL?, maxFiles: Int = 30, maxAgeMs: Int64 = 3 * 24 * 3_600_000,
        clock: @escaping () -> Int64 = Clock.nowMs) {
    guard let base = directory else { return nil }
    let dir = base.appendingPathComponent("outbox", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    self.directory = dir
    self.maxFiles = maxFiles
    self.maxAgeMs = maxAgeMs
    self.clock = clock
  }

  /// Files due for another attempt, oldest first. A batch the collector keeps
  /// failing is retried with growing pauses (one flush interval, doubling, at
  /// most ten minutes) instead of on every flush, and one older than three
  /// days is let go: its session has long been closed.
  func due(baseDelayMs: Int) -> [URL] {
    let now = clock()
    return list().filter { url in
      let created = Int64(url.lastPathComponent.split(separator: "-").first ?? "") ?? now
      if now - created > maxAgeMs { remove(url); return false }
      lock.lock(); defer { lock.unlock() }
      guard let a = attempts[url.lastPathComponent] else { return true }
      let wait = min(Int64(baseDelayMs) << Int64(min(a.count - 1, 10)), 600_000)
      return now - a.lastMs >= wait
    }
  }

  func failed(_ url: URL) {
    lock.lock(); defer { lock.unlock() }
    let n = (attempts[url.lastPathComponent]?.count ?? 0) + 1
    attempts[url.lastPathComponent] = (n, clock())
  }

  @discardableResult
  func save(_ data: Data) -> URL? {
    // Time-prefixed names sort in arrival order.
    let name = String(format: "%013lld-%@.json", Clock.nowMs(), UUID().uuidString)
    let url = directory.appendingPathComponent(name)
    guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
    trim()
    return url
  }

  func list() -> [URL] {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  func remove(_ url: URL) {
    lock.lock(); attempts[url.lastPathComponent] = nil; lock.unlock()
    try? FileManager.default.removeItem(at: url)
  }

  /// Bounded so a long offline stretch can't fill the disk; the oldest batches
  /// go first, keeping the most recent context.
  private func trim() {
    let files = list()
    guard files.count > maxFiles else { return }
    files.prefix(files.count - maxFiles).forEach(remove)
  }
}

/// Buffers events and ships them to the collector.
///
/// Frames are far heavier than DOM mutations, so batches are bounded by count
/// *and* flushed on a timer. A failed upload is kept on disk, not dropped:
/// mobile networks disappear mid-session far more often than desktop ones, and
/// a lost batch is an unwatchable gap in the replay.
final class Transport {
  private let config: ReplayOpsConfig
  private let session: URLSession
  private let queue = DispatchQueue(label: "ai.replayops.transport")
  private let outbox: Outbox?
  private let journal: Journal?

  private var pending: [ReplayEvent] = []
  /// Rough size of what is pending: frames are almost all of it.
  private var pendingBytes = 0
  /// A batch of a dozen detailed frames can pass several hundred KB: cut it
  /// early, so one upload stays small on a mobile network and well inside the
  /// collector's queue limit.
  static let maxBatchBytes = 200_000
  /// Used only when there is no writable storage at all.
  private let troubles = UploadTroubles()
  private var memoryRetry: [Data] = []
  /// Outbox files with an upload in flight, so a flush never sends one twice.
  private var inFlight: Set<String> = []
  private(set) var seq = 0
  private var timer: DispatchSourceTimer?

  private static let maxMemoryRetry = 20

  var makeBatch: (([ReplayEvent], Int) -> EventBatch)?
  /// Called on the transport queue after each batch is cut, with the next seq.
  var onSeq: ((Int) -> Void)?

  init(config: ReplayOpsConfig, outbox: Outbox? = Outbox(directory: Storage.directory), journal: Journal? = nil) {
    self.config = config
    self.outbox = outbox
    self.journal = journal
    let cfg = sdkSessionConfiguration()
    cfg.timeoutIntervalForRequest = 15
    cfg.waitsForConnectivity = false
    session = URLSession(configuration: cfg)
  }

  func start() {
    let t = DispatchSource.makeTimerSource(queue: queue)
    t.schedule(deadline: .now() + .milliseconds(config.flushIntervalMs),
               repeating: .milliseconds(config.flushIntervalMs))
    t.setEventHandler { [weak self] in self?.flushLocked() }
    t.resume()
    timer = t
    // Whatever an earlier launch could not send goes first.
    flush()
  }

  func stop() {
    timer?.cancel()
    timer = nil
    flush()
  }

  /// Drops everything not yet sent (opt-out).
  func discard() {
    journal?.discard()
    queue.async {
      self.pending = []
      self.pendingBytes = 0
      self.memoryRetry = []
    }
  }

  func enqueue(_ event: ReplayEvent) {
    queue.async {
      self.pending.append(event)
      self.journal?.append(event.json)
      self.pendingBytes += ((event.data["image"] as? String)?.utf8.count ?? 0) + 200
      if self.pending.count >= self.config.maxBatchEvents || self.pendingBytes >= Self.maxBatchBytes {
        self.flushLocked()
      }
    }
  }

  /// A batch built elsewhere (a crash report from the previous launch). Stored
  /// before it is sent, so it survives this launch crashing too.
  func enqueueBatch(_ body: [String: Any]) {
    queue.async {
      guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
      if let outbox = self.outbox, outbox.save(data) != nil {
        self.flushLocked()
      } else {
        self.post(data, file: nil)
      }
    }
  }

  func flush() {
    queue.async { self.flushLocked() }
  }

  private func flushLocked() {
    if !pending.isEmpty, let make = makeBatch {
      let batchSeq = seq
      let batch = make(pending, batchSeq)
      seq += 1
      journal?.cut(nextSeq: seq)
      pending = []
      pendingBytes = 0
      onSeq?(seq)
      if let data = try? JSONSerialization.data(withJSONObject: batch.json) {
        post(data, file: nil, journalSeq: batchSeq)
      } else {
        journal?.release(batchSeq)
      }
    }
    let retry = memoryRetry
    memoryRetry = []
    retry.forEach { post($0, file: nil) }
    for file in outbox?.due(baseDelayMs: config.flushIntervalMs) ?? [] where !inFlight.contains(file.lastPathComponent) {
      guard let data = try? Data(contentsOf: file) else { outbox?.remove(file); continue }
      inFlight.insert(file.lastPathComponent)
      post(data, file: file)
    }
  }

  /// `journalSeq`: the batch's journal segment, released once the batch is
  /// delivered, stored in the outbox, or rejected for good.
  private func post(_ data: Data, file: URL?, journalSeq: Int? = nil) {
    guard let url = URL(string: "\(config.endpoint.trimmedSlash)/v1/collect") else {
      if let journalSeq { journal?.release(journalSeq) }
      return
    }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
    req.httpBody = data

    session.dataTask(with: req) { [weak self] respData, response, error in
      guard let self else { return }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      Log.debug("upload status=\(status) bytes=\(data.count)"
        + (file != nil ? " (stored)" : "")
        + (error.map { " error=\($0.localizedDescription)" } ?? "")
        + (status >= 400 ? " body=\(String(data: respData ?? Data(), encoding: .utf8)?.prefix(300) ?? "")" : ""))
      if let trouble = UploadTrouble.of(endpoint: self.config.endpoint, status: status, error: error, answer: respData) {
        self.troubles.report(trouble)
      }
      // 4xx means the collector rejected the batch itself (bad key, over quota,
      // malformed) — retrying can only repeat it. Anything else is transient.
      let retriable = Self.isRetriable(status: status, failed: error != nil)
      self.queue.async {
        defer { if let journalSeq { self.journal?.release(journalSeq) } }
        if let file {
          self.inFlight.remove(file.lastPathComponent)
          if retriable { self.outbox?.failed(file) } else { self.outbox?.remove(file) }
          return
        }
        guard retriable else { return }
        if let outbox = self.outbox, outbox.save(data) != nil { return }
        self.memoryRetry.append(data)
        if self.memoryRetry.count > Self.maxMemoryRetry { self.memoryRetry.removeFirst() }
      }
    }.resume()
  }

  static func isRetriable(status: Int, failed: Bool) -> Bool {
    failed || status == 0 || status >= 500 || status == 429
  }
}

/// Why an upload failed, in words an integrator can act on.
struct UploadTrouble: Equatable {
  enum Kind { case plainHTTP, rejected, network }
  let kind: Kind
  let message: String

  static func of(endpoint: String, status: Int, error: Error?, answer: Data?) -> UploadTrouble? {
    if let error {
      if (error as? URLError)?.code == .cancelled { return nil }
      if (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection {
        return UploadTrouble(
          kind: .plainHTTP,
          message: "iOS blocks plain HTTP, so nothing reaches \(endpoint). Use an https:// endpoint, or add an "
            + "exception for this host under NSAppTransportSecurity in Info.plist.")
      }
      return UploadTrouble(
        kind: .network,
        message: "could not reach \(endpoint) (\(error.localizedDescription)); the recording is kept and sent later.")
    }
    guard status >= 400 else { return nil }
    let said = answer.flatMap { String(data: $0, encoding: .utf8) }.map { ": \($0.prefix(300))" } ?? ""
    return UploadTrouble(kind: .rejected, message: "\(endpoint) answered \(status)\(said)")
  }
}

/// Says each kind of trouble once per launch, whatever `debugLogging` is set to.
final class UploadTroubles: @unchecked Sendable {
  private let lock = NSLock()
  private var said: Set<UploadTrouble.Kind> = []
  private let say: (String) -> Void
  init(say: @escaping (String) -> Void = { NSLog("[ReplayOps] %@", $0) }) { self.say = say }

  func report(_ trouble: UploadTrouble) {
    lock.lock()
    let first = said.insert(trouble.kind).inserted
    lock.unlock()
    if first { say("upload failed: \(trouble.message)") }
  }
}

extension String {
  var trimmedSlash: String { hasSuffix("/") ? String(dropLast()) : self }
}

/// A configuration for the SDK's own sessions: never through the network
/// recorder, which exists only in UIKit builds (macOS builds the package for
/// `swift test` and `package-sdks.sh`).
func sdkSessionConfiguration() -> URLSessionConfiguration {
  #if canImport(UIKit)
  return NetworkCapturingProtocol.excluded(.ephemeral)
  #else
  return .ephemeral
  #endif
}
