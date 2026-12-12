import Foundation

/// The events of each batch, mirrored to disk until the batch is safe.
///
/// Events wait in memory for the next upload (a few seconds, or until the
/// batch is full). A crash, the system ending the app, or the user swiping it
/// away ends the process with no chance to send them, and those are exactly
/// the seconds worth watching. So every event is also appended to a segment
/// file for its batch, and the segment is deleted only once that batch has
/// been delivered or handed to the `Outbox`. A segment left by an earlier
/// launch is sent on the next one, under the session and batch number it
/// belongs to (the collector ignores a batch number it already has). Sentry's
/// session replay keeps its frames on disk for the same reason.
///
/// Segment `journal-<launch>-<seq>.jsonl`: the first line is the recording
/// context (session, batch number, user, screen), each further line one event.
/// All file work runs on one serial queue of its own, in call order, so a
/// frame never touches the disk on the main thread.
final class Journal {
  /// Far above one batch (cut at 200 KB); a guard against a stalled transport.
  static let maxBytes = 4_000_000

  let directory: URL
  private let prefix: String
  private let queue = DispatchQueue(label: "ai.replayops.journal", qos: .utility)
  private let lock = NSLock()
  private var _context: [String: Any] = [:]
  // Journal queue only.
  private var seq = 0
  private var bytes = 0
  private var discarded = false

  init?(directory: URL?) {
    guard let base = directory else { return nil }
    let dir = base.appendingPathComponent("journal", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    self.directory = dir
    prefix = "journal-\(UUID().uuidString.prefix(8))-"
  }

  /// Context without the batch number; set by the recorder whenever it changes.
  var context: [String: Any] {
    get { lock.lock(); defer { lock.unlock() }; return _context }
    set { lock.lock(); _context = newValue; lock.unlock() }
  }

  func segment(_ seq: Int) -> URL { directory.appendingPathComponent("\(prefix)\(seq).jsonl") }

  /// Queues one event for the batch being filled.
  func append(_ event: [String: Any]) {
    queue.async { [self] in
      guard !discarded, bytes <= Self.maxBytes,
            let line = try? JSONSerialization.data(withJSONObject: event) else { return }
      var out = Data()
      if bytes == 0 {
        var header = context
        header["seq"] = seq
        guard let h = try? JSONSerialization.data(withJSONObject: header) else { return }
        out.append(h)
        out.append(0x0A)
      }
      out.append(line)
      out.append(0x0A)
      let url = segment(seq)
      if bytes == 0 || !FileManager.default.fileExists(atPath: url.path) {
        guard (try? out.write(to: url)) != nil else { return }
      } else {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        guard (try? handle.seekToEnd()) != nil, (try? handle.write(contentsOf: out)) != nil else { return }
      }
      bytes += out.count
    }
  }

  /// Queues the switch to a new segment: what follows goes out as `nextSeq`.
  func cut(nextSeq: Int) {
    queue.async { [self] in
      seq = nextSeq
      bytes = 0
    }
  }

  /// Queues deleting batch `seq`'s segment: it was delivered or is in the outbox.
  func release(_ seq: Int) {
    queue.async { [self] in try? FileManager.default.removeItem(at: segment(seq)) }
  }

  /// Waits until queued work is done (tests, and the crash handler).
  func awaitIdle() {
    queue.sync {}
  }

  /// Drops this recording's segments (opt-out).
  func discard() {
    queue.async { [self] in
      discarded = true
      for url in Self.files(in: directory) where url.lastPathComponent.hasPrefix(prefix) {
        try? FileManager.default.removeItem(at: url)
      }
    }
  }

  /// A batch left behind: its context (with `seq`) and its events.
  struct Orphan {
    let context: [String: Any]
    let events: [ReplayEvent]
    var seq: Int { (context["seq"] as? Int) ?? 0 }
  }

  /// Segments of earlier launches, removed from disk as they are read. A torn
  /// last line (the process died mid write) is skipped.
  func takeOrphans() -> [Orphan] {
    queue.sync {
      let files = Self.files(in: directory).filter { !$0.lastPathComponent.hasPrefix(prefix) }
      let dated = files.map { url -> (URL, Date) in
        (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
      }
      // Oldest first; segments written in the same instant by batch number.
      let seqOf = { (url: URL) in Int(url.deletingPathExtension().lastPathComponent.split(separator: "-").last ?? "") ?? 0 }
      return dated.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : seqOf($0.0) < seqOf($1.0) }.compactMap { url, _ in
        defer { try? FileManager.default.removeItem(at: url) }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.maxBytes * 2,
              let data = try? Data(contentsOf: url) else { return nil }
        let parsed = data.split(separator: 0x0A).compactMap {
          (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any]
        }
        guard let context = parsed.first, context["sessionId"] is String else { return nil }
        let events = parsed.dropFirst().compactMap { json -> ReplayEvent? in
          guard let raw = json["type"] as? Int, let type = EventType(rawValue: raw),
                let ts = (json["timestamp"] as? NSNumber)?.int64Value else { return nil }
          return ReplayEvent(type: type, timestamp: ts, data: json["data"] as? [String: Any] ?? [:])
        }
        return events.isEmpty ? nil : Orphan(context: context, events: events)
      }
    }
  }

  private static func files(in directory: URL) -> [URL] {
    let all = (try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
    return all.filter { $0.lastPathComponent.hasPrefix("journal-") && $0.pathExtension == "jsonl" }
  }
}
