import XCTest
@testable import ReplayOps

/// The report is the only thing that survives a crash. These pin down how it is
/// read back and what a developer ends up seeing in the Error Inbox.
final class CrashReportTests: XCTestCase {
  private let appUUID = "00112233445566778899aabbccddeeff"

  private func report(signal: String = "11 SIGSEGV", reason: String = "", lr: String = "0x0000000000000000",
                      frames: [String] = ["0x0000000100004010", "0x0000000100004200"], end: Bool = true) -> String {
    var text = """
    replayops-crash 1
    time 1765400000123
    signal \(signal)
    code 1
    fault 0x0000000000000008
    lr \(lr)
    context {"sessionId":"6b1c0b6e-0000-4000-8000-000000000001","seq":4,"screen":"Cart"}
    reason-begin
    \(reason)
    reason-end
    frames

    """
    text += frames.joined(separator: "\n") + "\nimages\n"
    text += "0x0000000100000000 0x0000000100010000 0x0000000100000000 \(appUUID) /var/containers/Bundle/Application/X/My.app/MyApp\n"
    if end { text += "end\n" }
    return text
  }

  func testParsesEveryField() {
    let r = CrashReport.parse(report())!
    XCTAssertEqual(r.timeMs, 1_765_400_000_123)
    XCTAssertEqual(r.signal, 11)
    XCTAssertEqual(r.signalName, "SIGSEGV")
    XCTAssertEqual(r.fault, 8)
    XCTAssertEqual(r.frames, [0x1_0000_4010, 0x1_0000_4200])
    XCTAssertEqual(r.images.count, 1)
    XCTAssertEqual(r.images.first?.path, "/var/containers/Bundle/Application/X/My.app/MyApp")
    XCTAssertEqual(r.images.first?.uuid.count, 16)
    XCTAssertEqual(r.context["sessionId"] as? String, "6b1c0b6e-0000-4000-8000-000000000001")
    XCTAssertEqual(r.context["seq"] as? Int, 4)
  }

  func testATruncatedReportIsIgnored() {
    // The handler died while writing: half a report must not become a bogus crash.
    XCTAssertNil(CrashReport.parse(report(end: false)))
    XCTAssertNil(CrashReport.parse("garbage"))
  }

  func testSignalsAreNamedTheWayIOSDevelopersKnowThem() {
    XCTAssertEqual(CrashReport.parse(report())!.message, "SIGSEGV (EXC_BAD_ACCESS) at 0x0000000000000008")
    XCTAssertEqual(CrashReport.parse(report(signal: "5 SIGTRAP"))!.message,
                   "SIGTRAP (EXC_BREAKPOINT): Swift runtime failure")
    XCTAssertEqual(CrashReport.parse(report(signal: "6 SIGABRT"))!.message, "SIGABRT: abort() called")
    XCTAssertEqual(CrashReport.parse(report())!.kind, "signal")
  }

  func testAnExceptionKeepsItsNameAndItsOwnStack() {
    let reason = """
    NSRangeException: *** index 5 beyond bounds [0 .. 2]
    0   CoreFoundation                      0x00000001804b4f20 __exceptionPreprocess + 164
    1   MyApp                               0x0000000100004010 $s5MyApp4CartC8checkoutyyF + 136
    """
    let r = CrashReport.parse(report(signal: "6 SIGABRT", reason: reason))!
    XCTAssertEqual(r.message, "NSRangeException: *** index 5 beyond bounds [0 .. 2]")
    // Grouped as before the signal handler existed, so the inbox doesn't split.
    XCTAssertEqual(r.kind, "crash")
    let stack = r.stack { _, _ in nil }
    XCTAssertTrue(stack.hasPrefix("0   CoreFoundation"))
    XCTAssertTrue(stack.contains("$s5MyApp4CartC8checkoutyyF + 136"))
  }

  func testFramesUseTheLayoutTheServerDemangles() {
    let r = CrashReport.parse(report())!
    let stack = r.stack { address, _ in address == 0x1_0000_4010 ? "$s5MyApp4CartC8checkoutyyF + 16" : nil }
    let lines = stack.components(separatedBy: "\n")
    // `N  Image  0x<16 hex>  symbol`: the shape looksLikeIosStack/demangleSwiftStack read.
    XCTAssertNotNil(lines[0].range(of: #"^0\s+MyApp\s+0x0000000100004010 \$s5MyApp4CartC8checkoutyyF \+ 16$"#,
                                   options: .regularExpression))
    // No symbol: image base + offset, which a dSYM can still resolve later.
    XCTAssertTrue(lines[1].hasSuffix("0x100000000 + 16896"))
    XCTAssertTrue(stack.contains("Binary Images:"))
    XCTAssertTrue(stack.contains("<\(appUUID)>"))
  }

  func testALeafFunctionsCallerComesFromLR() {
    // objc_msgSend crashed: its caller is only in lr.
    let r = CrashReport.parse(report(lr: "0x0000000100004100", frames: ["0x0000000100004010", "0x0000000100004200"]))!
    let lines = r.stack { _, _ in nil }.components(separatedBy: "\n")
    XCTAssertTrue(lines[1].contains("0x0000000100004100"))
    XCTAssertTrue(lines[2].contains("0x0000000100004200"))
  }

  func testLRAlreadyOnTheStackIsNotRepeated() {
    let r = CrashReport.parse(report(lr: "0x0000000100004200"))!
    XCTAssertEqual(r.stack { _, _ in nil }.components(separatedBy: "\n").filter { $0.contains("0x0000000100004200") }.count, 1)
  }
}
