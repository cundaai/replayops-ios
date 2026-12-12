import Foundation
#if canImport(ReplayOpsCrash)
@_implementationOnly import ReplayOpsCrash // Swift Package Manager: a separate C target, kept out of the public interface
#endif

/// A crash written by the signal handler in the previous launch, read back in a
/// healthy process. Kept free of UIKit so the parsing and formatting rules can
/// be tested anywhere.
struct CrashReport: Equatable {
  struct Image: Equatable {
    let start: UInt64
    let end: UInt64
    let header: UInt64
    let uuid: [UInt8]
    let path: String
  }

  var timeMs: Int64 = 0
  var signal: Int32 = 0
  var signalName = ""
  var code: Int32 = 0
  var fault: UInt64 = 0
  var lr: UInt64 = 0
  var context: [String: Any] = [:]
  var reason = ""
  var frames: [UInt64] = []
  var images: [Image] = []

  static func == (a: CrashReport, b: CrashReport) -> Bool {
    a.timeMs == b.timeMs && a.signal == b.signal && a.frames == b.frames && a.images == b.images
      && a.reason == b.reason
  }

  /// Parses the handler's line format. Returns nil for anything that isn't a
  /// complete report (a crash while writing it leaves a truncated file).
  static func parse(_ text: String) -> CrashReport? {
    var lines = text.components(separatedBy: "\n")[...]
    guard lines.first == "replayops-crash 1" else { return nil }
    lines = lines.dropFirst()
    var report = CrashReport()
    var section = "header"
    var reasonLines: [String] = []
    var complete = false
    for line in lines {
      switch section {
      case "reason":
        if line == "reason-end" { section = "header" } else { reasonLines.append(line) }
        continue
      case "frames":
        if line == "images" { section = "images"; continue }
        if let v = hex(line) { report.frames.append(v) }
        continue
      case "images":
        if line == "end" { complete = true; section = "done"; continue }
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count == 5, let s = hex(String(parts[0])), let e = hex(String(parts[1])),
              let h = hex(String(parts[2])) else { continue }
        report.images.append(Image(start: s, end: e, header: h, uuid: bytes(String(parts[3])), path: String(parts[4])))
        continue
      default:
        break
      }
      if line == "reason-begin" { section = "reason"; continue }
      if line == "frames" { section = "frames"; continue }
      let (key, value) = split(line)
      switch key {
      case "time": report.timeMs = Int64(value) ?? 0
      case "signal":
        let p = value.split(separator: " ")
        report.signal = Int32(p.first ?? "") ?? 0
        report.signalName = p.count > 1 ? String(p[1]) : ""
      case "code": report.code = Int32(value) ?? 0
      case "fault": report.fault = hex(value) ?? 0
      case "lr": report.lr = hex(value) ?? 0
      case "context":
        if let data = value.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
          report.context = obj
        }
      default: break
      }
    }
    report.reason = reasonLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return complete ? report : nil
  }

  /// An uncaught NSException reports its own name and reason; anything else is
  /// named after the signal, in the words an iOS developer already knows.
  var message: String {
    if let first = reason.components(separatedBy: "\n").first, !first.isEmpty { return first }
    switch signalName {
    case "SIGSEGV", "SIGBUS":
      return "\(signalName) (EXC_BAD_ACCESS) at \(Self.hex16(fault))"
    case "SIGTRAP":
      return "SIGTRAP (EXC_BREAKPOINT): Swift runtime failure"
    case "SIGILL":
      return "SIGILL (EXC_BAD_INSTRUCTION)"
    case "SIGABRT":
      return "SIGABRT: abort() called"
    case "SIGFPE":
      return "SIGFPE (EXC_ARITHMETIC)"
    default:
      return "\(signalName.isEmpty ? "Signal \(signal)" : signalName)"
    }
  }

  /// "crash" keeps an NSException grouped the way it always was; a signal is
  /// grouped by where it happened as well, since its message alone ("SIGSEGV")
  /// would put every segfault in an app into one inbox entry.
  var kind: String { reason.isEmpty ? "signal" : "crash" }

  /// The exception's own stack when there is one (it shows where the exception
  /// was thrown, not where abort() ran); otherwise the walked frames.
  func stack(symbolicate: (UInt64, Image?) -> String?) -> String {
    let reasonStack = reason.components(separatedBy: "\n").dropFirst()
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    var lines: [String]
    if !reasonStack.isEmpty {
      lines = Array(reasonStack)
    } else {
      var addresses = frames
      // A crash in a leaf function (objc_msgSend on a freed object, strlen on
      // a bad pointer) keeps its caller in lr, not on the stack.
      if lr != 0, addresses.count >= 1, !addresses.dropFirst().prefix(1).contains(lr), addresses.first != lr {
        addresses.insert(lr, at: min(1, addresses.count))
      }
      lines = addresses.enumerated().map { i, address in
        let image = images.first { address >= $0.start && address < $0.end }
        return StackFormat.line(index: i, address: address, image: image?.path,
                                symbol: symbolicate(address, image),
                                imageHeader: image?.header)
      }
    }
    let used = images.map {
      "\(Self.hex16($0.start)) - \(Self.hex16($0.end)) \(StackFormat.name($0.path)) <\(Self.uuidString($0.uuid))> \($0.path)"
    }
    if !used.isEmpty { lines += ["", "Binary Images:"] + used }
    return lines.joined(separator: "\n")
  }

  // ── helpers ──

  private static func split(_ line: String) -> (String, String) {
    guard let i = line.firstIndex(of: " ") else { return (line, "") }
    return (String(line[..<i]), String(line[line.index(after: i)...]))
  }

  static func hex(_ s: String) -> UInt64? {
    let t = s.hasPrefix("0x") ? String(s.dropFirst(2)) : s
    return t.isEmpty ? nil : UInt64(t, radix: 16)
  }

  static func hex16(_ v: UInt64) -> String { String(format: "0x%016llx", v) }

  private static func bytes(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = hex.startIndex
    while i < hex.endIndex, let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) {
      if let b = UInt8(hex[i..<j], radix: 16) { out.append(b) }
      i = j
    }
    return out
  }

  static func uuidString(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }
}

/// One frame line in the layout Apple's own crash reports and
/// `Thread.callStackSymbols` use, which the server's Swift demangler reads:
///
///     3   MyApp   0x0000000104a1c2c8 $s5MyApp4CartC8checkoutyyF + 136
enum StackFormat {
  static func line(index: Int, address: UInt64, image: String?, symbol: String?, imageHeader: UInt64?) -> String {
    let name = image.map(Self.name) ?? "???"
    let tail: String
    if let symbol {
      tail = symbol
    } else if let imageHeader {
      tail = "\(String(format: "0x%llx", imageHeader)) + \(address &- imageHeader)"
    } else {
      tail = "???"
    }
    return "\(String(index).padding(toLength: 4, withPad: " ", startingAt: 0))\(name.padding(toLength: max(name.count, 30), withPad: " ", startingAt: 0)) \(CrashReport.hex16(address)) \(tail)"
  }

  static func name(_ path: String) -> String {
    (path as NSString).lastPathComponent
  }
}

/// Turns addresses into symbols with what the running process knows.
enum Symbolicator {
  /// For a frame from *this* process (a hang sample).
  static func symbol(at address: UInt64) -> String? {
    var info = Dl_info()
    guard dladdr(UnsafeRawPointer(bitPattern: UInt(address)), &info) != 0,
          let name = info.dli_sname, let start = info.dli_saddr else { return nil }
    let offset = address &- UInt64(UInt(bitPattern: start))
    return "\(String(cString: name)) + \(offset)"
  }

  /// For a frame from the crashed launch: the same binary is loaded again at a
  /// different address (ASLR), found by UUID, and the offset carried across.
  static func symbol(at address: UInt64, in image: CrashReport.Image?) -> String? {
    guard let image, image.uuid.count == 16 else { return nil }
    // The report is read at launch, before the crash handler (which fills the
    // image table) is installed: without this, no binary is found by UUID and
    // every frame stays an offset.
    ro_images_track()
    var header: UInt = 0
    let found = image.uuid.withUnsafeBufferPointer { ro_image_header_for_uuid($0.baseAddress, &header) }
    guard found != 0 else { return nil }
    return symbol(at: UInt64(header) &+ (address &- image.header))
  }

  /// Formats the frames of a live sample.
  /// A stack of this process with the "Binary Images" a crash report has, so
  /// the server can name stripped frames from uploaded dSYM symbols.
  static func reportStack(_ frames: [UInt64]) -> String {
    ro_images_track()
    var images: [String] = []
    var seen = Set<UInt64>()
    for address in frames {
      var start: UInt = 0
      var end: UInt = 0
      var path: UnsafePointer<CChar>?
      var header: UInt = 0
      var uuid = [UInt8](repeating: 0, count: 16)
      guard ro_image_bounds(UInt(address), &start, &end) != 0, !seen.contains(UInt64(start)),
            ro_image_for_address(UInt(address), &path, &header, &uuid) != 0 else { continue }
      seen.insert(UInt64(start))
      let p = path.map { String(cString: $0) } ?? "?"
      images.append("\(CrashReport.hex16(UInt64(start))) - \(CrashReport.hex16(UInt64(end))) \(StackFormat.name(p)) <\(CrashReport.uuidString(uuid))> \(p)")
    }
    let lines = stack(frames)
    return images.isEmpty ? lines : lines + "\n\nBinary Images:\n" + images.joined(separator: "\n")
  }

  static func stack(_ frames: [UInt64]) -> String {
    frames.enumerated().map { i, address in
      var path: UnsafePointer<CChar>?
      var header: UInt = 0
      var uuid = [UInt8](repeating: 0, count: 16)
      let known = ro_image_for_address(UInt(address), &path, &header, &uuid) != 0
      return StackFormat.line(index: i, address: address,
                              image: known ? path.map { String(cString: $0) } : nil,
                              symbol: symbol(at: address),
                              imageHeader: known ? UInt64(header) : nil)
    }.joined(separator: "\n")
  }
}
