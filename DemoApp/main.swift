// A small app that exercises the SDK end to end: two screens, a masked field,
// taps and a scroll. Used to verify that a real recording reaches the collector
// and replays in the dashboard.
import SwiftUI
import UIKit
import WebKit

final class CartViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor(red: 0.89, green: 0.91, blue: 0.94, alpha: 1)
    title = "Cart"

    let heading = UILabel(frame: CGRect(x: 24, y: 80, width: 320, height: 40))
    heading.text = "Your cart"
    heading.font = .boldSystemFont(ofSize: 28)
    view.addSubview(heading)

    // A value that must never appear in a recording: a plain label, so the app
    // has to say so — exactly the case ReplayOps.mask(_:) exists for.
    let card = UILabel(frame: CGRect(x: 24, y: 140, width: 320, height: 30))
    card.text = "4242 4242 4242 4242"
    card.accessibilityIdentifier = "CardNumberLabel"
    view.addSubview(card)
    ReplayOps.mask(card)

    // Typed input is masked without anyone asking.
    let promo = UITextField(frame: CGRect(x: 24, y: 176, width: 320, height: 34))
    promo.borderStyle = .roundedRect
    promo.text = "SECRET-PROMO-2026"
    promo.accessibilityIdentifier = "PromoField"
    view.addSubview(promo)

    let table = UITableView(frame: CGRect(x: 0, y: 200, width: view.bounds.width, height: 380))
    table.dataSource = self
    table.accessibilityIdentifier = "CartTable"
    view.addSubview(table)

    let button = UIButton(type: .system)
    button.frame = CGRect(x: 24, y: 620, width: view.bounds.width - 48, height: 54)
    button.setTitle("Checkout", for: .normal)
    button.backgroundColor = .systemTeal
    button.setTitleColor(.white, for: .normal)
    button.accessibilityIdentifier = "CheckoutButton"
    button.addTarget(self, action: #selector(checkout), for: .touchUpInside)
    view.addSubview(button)
  }

  /// Fires two requests so the replay's Network panel has something real in it:
  /// one that succeeds and one that can't resolve.
  private func exerciseNetwork() {
    URLSession.shared.dataTask(with: URL(string: "https://replayops.ai/healthz")!) { _, _, _ in }.resume()
    URLSession.shared.dataTask(with: URL(string: "https://definitely-not-a-real-host.invalid/api")!) { _, _, _ in }.resume()
    // An app's own session, as API clients build them: recorded too (0.3.0).
    ownSession.dataTask(with: URL(string: "https://replayops.ai/healthz?via=own-session")!) { _, _, _ in }.resume()
  }

  private lazy var ownSession = URLSession(configuration: .ephemeral)

  /// Deliberate crash, to see exactly what the SDK captures.
  @objc private func crashOnPurpose() {
    NSException(name: .invalidArgumentException, reason: "cart is empty", userInfo: nil).raise()
  }

  @objc private func checkout() {
    exerciseNetwork()
    if ProcessInfo.processInfo.environment["RO_CRASH"] == "1" {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.crashOnPurpose() }
    }
    ReplayOps.track("checkout_started", properties: ["items": 3])
    navigationController?.pushViewController(CheckoutViewController(), animated: true)
  }

  /// Failures the SDK must report, chosen with RO_ACTION: a Swift runtime
  /// trap, a bad memory access, a blocked main thread (0.2.0), an error the
  /// app caught and reported (0.3.0).
  private func runAction() {
    switch ProcessInfo.processInfo.environment["RO_ACTION"] {
    case "swiftcrash":
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.outOfRange() }
    case "segv":
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        UnsafeMutablePointer<Int>(bitPattern: 8)!.pointee = 42
      }
    case "captureerror":
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        ReplayOps.captureError(DemoError.cartEmpty(items: 0), message: "Checkout refused")
      }
    case "hang":
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        let until = Date().addingTimeInterval(3)
        while Date() < until {}
      }
    default:
      break
    }
  }

  enum DemoError: Error { case cartEmpty(items: Int) }

  @inline(never) private func outOfRange() {
    let items = [1, 2, 3]
    let index = Int(ProcessInfo.processInfo.environment["RO_INDEX"] ?? "5") ?? 5
    NSLog("[demo] item %d", items[index])
  }

  private var actionRan = false

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if !actionRan { actionRan = true; runAction() }
    // Self-driving so a verification run needs no UI automation: scroll the
    // list, then move to the next screen, then come back.
    guard ProcessInfo.processInfo.environment["RO_AUTOPILOT"] == "1" else { return }
    let table = view.subviews.compactMap { $0 as? UITableView }.first
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
      table?.setContentOffset(CGPoint(x: 0, y: 240), animated: true)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.checkout() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
      self.navigationController?.popViewController(animated: true)
    }
  }
}

extension CartViewController: UITableViewDataSource {
  func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { 20 }
  func tableView(_ t: UITableView, cellForRowAt i: IndexPath) -> UITableViewCell {
    let cell = UITableViewCell()
    cell.textLabel?.text = "Item \(i.row + 1) — 149 TL"
    return cell
  }
}

final class CheckoutViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor(red: 1, green: 0.89, blue: 0.89, alpha: 1)
    title = "Checkout"
    let label = UILabel(frame: CGRect(x: 24, y: 120, width: 320, height: 40))
    label.text = "Payment"
    label.font = .boldSystemFont(ofSize: 26)
    view.addSubview(label)

    // A web view's fields are DOM elements the SDK can't see: covered whole.
    let web = WKWebView(frame: CGRect(x: 24, y: 180, width: view.bounds.width - 48, height: 160))
    web.loadHTMLString("<h2>Web content</h2><input value='typed in a web view'>", baseURL: nil)
    view.addSubview(web)
  }
}

class AppDelegate: UIResponder, UIApplicationDelegate {
  var window: UIWindow?
  func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    var config = ReplayOpsConfig(
      projectId: ProcessInfo.processInfo.environment["RO_PROJECT"] ?? "",
      apiKey: ProcessInfo.processInfo.environment["RO_KEY"] ?? "",
      endpoint: ProcessInfo.processInfo.environment["RO_ENDPOINT"] ?? "https://replayops.ai"
    )
    config.minFrameIntervalMs = 500
    config.flushIntervalMs = 3000
    config.debugLogging = true
    // Frame scale/quality are the two knobs worth sweeping against a real
    // screen; overriding them here keeps a comparison run to a relaunch.
    if let s = ProcessInfo.processInfo.environment["RO_SCALE"], let v = Double(s) {
      config.frameScale = CGFloat(v)
    }
    if let q = ProcessInfo.processInfo.environment["RO_QUALITY"], let v = Double(q) {
      config.frameQuality = CGFloat(v)
    }
    if ProcessInfo.processInfo.environment["RO_MASK_ALL_TEXT"] == "1" { config.maskAllText = true }
    ReplayOps.start(config)
    NSLog("[demo] session=%@", ReplayOps.sessionId ?? "nil")
    ReplayOps.identify(userId: "demo-user", traits: ["email": "demo@example.com"])

    window = UIWindow(frame: UIScreen.main.bounds)
    // RO_SCREEN=swiftui: the SwiftUI masking probe (SwiftUIProbe.swift).
    if ProcessInfo.processInfo.environment["RO_SCREEN"] == "swiftui" {
      window?.rootViewController = UIHostingController(rootView: SwiftUIProbe())
    } else {
      window?.rootViewController = UINavigationController(rootViewController: CartViewController())
    }
    window?.makeKeyAndVisible()
    if ProcessInfo.processInfo.environment["RO_DUMP_LAYERS"] == "1", let window {
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { LayerDump.dump(window) }
    }
    return true
  }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
