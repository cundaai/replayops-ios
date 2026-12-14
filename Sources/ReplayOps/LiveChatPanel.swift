#if canImport(UIKit)
import UIKit

/**
 The chat panel a user sees when an operator writes to them during Live.

 It sits in the app's own key window, on top of everything, so the operator
 sees it in the stream too and recording keeps reading the same window (a
 separate window would become key while the user types and hide the app from
 the frames). The reply field is a plain text field, masked like any other.
 */
@MainActor
final class LiveChatPanel: NSObject, UITextFieldDelegate {
  static let shared = LiveChatPanel()

  /// Lines shown: the latest few, enough to follow a short exchange.
  static let maxLines = 6

  private var container: UIView?
  private var stack: UIStackView?
  private var field: UITextField?
  private var onSend: ((String) -> Void)?
  private(set) var lines: [(fromOperator: Bool, text: String)] = []

  /// Shows the panel (creating it on first use) with one more operator line.
  func show(operatorMessage text: String, onSend: @escaping (String) -> Void) {
    self.onSend = onSend
    append(fromOperator: true, text)
    guard let window = FrameCapturer.keyWindow() else { return }
    if container?.superview !== window { build(in: window) }
    container?.isHidden = false
    render()
  }

  func append(fromOperator: Bool, _ text: String) {
    lines.append((fromOperator, String(text.prefix(1_000))))
    if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
  }

  func dismiss() {
    field?.resignFirstResponder()
    container?.isHidden = true
  }

  private func build(in window: UIWindow) {
    container?.removeFromSuperview()
    let box = UIView()
    box.translatesAutoresizingMaskIntoConstraints = false
    box.backgroundColor = .secondarySystemBackground
    box.layer.cornerRadius = 14
    box.layer.shadowOpacity = 0.25
    box.layer.shadowRadius = 8
    box.accessibilityIdentifier = "replayops-live-chat"

    let title = UILabel()
    title.text = "Support"
    title.font = .preferredFont(forTextStyle: .headline)
    let close = UIButton(type: .close)
    close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
    let header = UIStackView(arrangedSubviews: [title, UIView(), close])

    let lineStack = UIStackView()
    lineStack.axis = .vertical
    lineStack.spacing = 4

    let input = UITextField()
    input.borderStyle = .roundedRect
    input.placeholder = "Reply"
    input.returnKeyType = .send
    input.delegate = self
    let send = UIButton(type: .system)
    send.setTitle("Send", for: .normal)
    send.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
    let row = UIStackView(arrangedSubviews: [input, send])
    row.spacing = 8

    let column = UIStackView(arrangedSubviews: [header, lineStack, row])
    column.axis = .vertical
    column.spacing = 8
    column.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(column)
    window.addSubview(box)
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
      column.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
      column.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
      column.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
      box.leadingAnchor.constraint(equalTo: window.safeAreaLayoutGuide.leadingAnchor, constant: 12),
      box.trailingAnchor.constraint(equalTo: window.safeAreaLayoutGuide.trailingAnchor, constant: -12),
    ])
    // Above the keyboard where the OS can say where it is (iOS 15+), above the home indicator otherwise.
    if #available(iOS 15.0, *) {
      box.bottomAnchor.constraint(equalTo: window.keyboardLayoutGuide.topAnchor, constant: -12).isActive = true
    } else {
      box.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -12).isActive = true
    }
    container = box
    stack = lineStack
    field = input
  }

  private func render() {
    guard let stack else { return }
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for line in lines {
      let label = UILabel()
      label.numberOfLines = 0
      label.font = .preferredFont(forTextStyle: .subheadline)
      label.text = line.text
      label.textAlignment = line.fromOperator ? .left : .right
      label.textColor = line.fromOperator ? .label : .secondaryLabel
      stack.addArrangedSubview(label)
    }
    container?.superview?.bringSubviewToFront(container!)
  }

  @objc private func closeTapped() { dismiss() }

  @objc private func sendTapped() { submit() }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    submit()
    return false
  }

  private func submit() {
    let text = (field?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    field?.text = ""
    append(fromOperator: false, text)
    render()
    onSend?(text)
  }
}
#endif
