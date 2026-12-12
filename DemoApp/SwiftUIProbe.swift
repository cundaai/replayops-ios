// SwiftUI verification screen (0.5.0): every kind of SwiftUI content the mask
// has to find, plus a PIN pad that pauses touch recording. Launched with
// RO_SCREEN=swiftui; RO_MASK_ALL_TEXT=1 turns on maskAllText.
//
// RO_DUMP_LAYERS=1 prints the window's view and layer tree with class names,
// which is how a new iOS release's SwiftUI renderers are found.
import SwiftUI
import UIKit

struct SwiftUIProbe: View {
  @State private var email = "jane@example.com"
  @State private var password = "hunter2-secret"
  @State private var notes = "Multi-line note: call 0532 000 00 00"
  @State private var showPin = ProcessInfo.processInfo.environment["RO_PIN"] == "1"

  var body: some View {
    NavigationView {
      VStack(alignment: .leading, spacing: 12) {
        Text("SwiftUI probe").font(.title).bold()
        Text("Plain SwiftUI Text 1234")
        TextField("Email", text: $email)
          .textFieldStyle(.roundedBorder)
          .accessibilityIdentifier("SwiftUIEmail")
        SecureField("Password", text: $password)
          .textFieldStyle(.roundedBorder)
          .accessibilityIdentifier("SwiftUIPassword")
        TextField("Notes", text: $notes, axis: .vertical)
          .textFieldStyle(.roundedBorder)
          .lineLimit(2...3)
        HStack {
          Image(systemName: "creditcard.fill").font(.title)
          Text("IBAN TR12 0006 1005 1978 6457 8413 26")
            .font(.footnote)
        }
        .padding(8)
        .background(Color.yellow.opacity(0.3))
        .replayOpsMask()
        Text("Marked above: masked whole").font(.caption)
        NavigationLink("PIN pad", destination: PinPad(), isActive: $showPin)
          .accessibilityIdentifier("PinLink")
        Spacer()
      }
      .padding()
      .navigationBarHidden(true)
    }
    .navigationViewStyle(.stack)
  }
}

/// A PIN keypad: where a finger lands is the PIN, so touch recording is paused
/// while it is on screen. Frames (with the masked dots) keep coming.
struct PinPad: View {
  @State private var digits = ""

  var body: some View {
    VStack(spacing: 16) {
      Text("Enter PIN").font(.title2)
      Text(String(repeating: "●", count: digits.count) + String(repeating: "○", count: max(0, 4 - digits.count)))
        .font(.largeTitle)
        .replayOpsMask()
      ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
        HStack(spacing: 16) {
          ForEach(row, id: \.self) { n in
            Button("\(n)") { if digits.count < 4 { digits += "\(n)" } }
              .font(.title)
              .frame(width: 72, height: 72)
              .background(Color.gray.opacity(0.2))
              .clipShape(Circle())
              .accessibilityIdentifier("Pin\(n)")
          }
        }
      }
    }
    .onAppear { ReplayOps.pauseTouchTracking() }
    .onDisappear { ReplayOps.resumeTouchTracking() }
  }
}

enum LayerDump {
  static func dump(_ window: UIWindow) {
    var lines: [String] = []
    func visit(_ layer: CALayer, depth: Int) {
      let view = layer.delegate as? UIView
      let frame = layer.convert(layer.bounds, to: window.layer).integral
      let owner = view.map { " view=\(NSStringFromClass(type(of: $0)))" } ?? ""
      lines.append("\(String(repeating: "  ", count: depth))\(NSStringFromClass(type(of: layer)))\(owner) \(frame)")
      for sub in layer.sublayers ?? [] { visit(sub, depth: depth + 1) }
    }
    visit(window.layer, depth: 0)
    // The log truncates long lines; the file has all of it.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("layers.txt")
    try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    NSLog("[demo] layer tree (%d layers): %@", lines.count, file.path)
  }
}
