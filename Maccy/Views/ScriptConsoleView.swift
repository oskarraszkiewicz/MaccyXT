import AppKit
import SwiftUI

struct ScriptConsoleView: View {
  @Bindable var session: ScriptConsoleSession
  @State private var inputFocusRequest = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Image(systemName: "terminal")
        Text(session.command.displayTitle).font(.headline)
        Spacer()
        status
      }
      ConsoleLogView(text: session.log)
        .frame(minHeight: 240, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
      if let error = session.inputError {
        Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
      }
      HStack(spacing: SettingsSpacing.action) {
        ConsoleInputView(text: $session.inputText, enabled: session.state == .running && session.inputOpen,
                         focusRequest: inputFocusRequest, onSubmit: { session.sendLine() })
          .frame(maxWidth: .infinity, minHeight: 22)
          .focusOnPopupAttachment()
        ActionButtonRow {
          Button {
            session.sendLine()
            inputFocusRequest += 1
          } label: {
            Text("Send").frame(maxWidth: .infinity)
          }
          .disabled(!session.canSend)
          Button(action: session.sendEOF) { Text("Send EOF").frame(maxWidth: .infinity) }
            .disabled(session.state != .running || !session.inputOpen)
          Button(role: .destructive, action: session.stop) { Text("Stop").frame(maxWidth: .infinity) }
            .disabled(session.state != .running)
        }
        .controlSize(.regular)
      }
    }
    .padding(16)
    .frame(minWidth: 640, minHeight: 400)
  }

  @ViewBuilder private var status: some View {
    switch session.state {
    case .ready: Text("Ready").foregroundStyle(.secondary)
    case .running: ProgressView().controlSize(.small); Text("Running")
    case .completed: Text("Completed").foregroundStyle(.secondary)
    case .failed(let message):
      Text("Failed").foregroundStyle(.red).help(message)
    case .stopped: Text("Stopped").foregroundStyle(.secondary)
    }
    if case .failed(let message) = session.state {
      Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
    }
  }
}

/// A native field keeps Return in the console and uses the window's field editor,
/// including its private pasteboard in tests. SwiftUI's TextField owns a separate editor.
private struct ConsoleInputView: NSViewRepresentable {
  @Binding var text: String
  let enabled: Bool
  let focusRequest: Int
  let onSubmit: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField(string: text)
    field.placeholderString = String(localized: "Standard input")
    field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    field.usesSingleLineMode = true
    field.lineBreakMode = .byClipping
    field.delegate = context.coordinator
    field.setAccessibilityIdentifier("script-console-input")
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.parent = self
    if field.stringValue != text { field.stringValue = text }
    field.isEnabled = enabled
    if context.coordinator.lastFocusRequest != focusRequest {
      context.coordinator.lastFocusRequest = focusRequest
      if let window = field.window, enabled { focusPopupSearchField(in: window) }
    }
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: ConsoleInputView
    var lastFocusRequest: Int

    init(_ parent: ConsoleInputView) {
      self.parent = parent
      lastFocusRequest = parent.focusRequest
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      parent.text = field.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
      parent.onSubmit()
      return true
    }
  }
}

/// Native incremental text storage avoids rebuilding a large SwiftUI Text for
/// every log event. Follow the tail only while the user is already at the bottom.
private struct ConsoleLogView: NSViewRepresentable {
  let text: String

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    let view: NSTextView
    if AppDelegate.isTesting {
      view = TestingClipboardFieldEditor()
      view.isFieldEditor = false
      scroll.documentView = view
    } else {
      view = scroll.documentView as! NSTextView
    }
    view.isEditable = false
    view.isSelectable = true
    view.isRichText = false
    view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    view.textContainerInset = NSSize(width: 8, height: 8)
    view.minSize = .zero
    view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]
    view.textContainer?.widthTracksTextView = true
    view.textContainer?.heightTracksTextView = false
    view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
    view.setAccessibilityIdentifier("script-console-log")
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? NSTextView else { return }
    let oldLength = view.textStorage?.length ?? 0
    let source = text as NSString
    guard source.length != oldLength else { return }
    let followsTail = view.visibleRect.maxY >= view.bounds.maxY - 24
    if source.length > oldLength {
      view.textStorage?.append(NSAttributedString(string: source.substring(from: oldLength), attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.textColor
      ]))
    } else {
      view.string = text
    }
    if followsTail { view.scrollRangeToVisible(NSRange(location: source.length, length: 0)) }
  }
}

@MainActor
final class ScriptConsoleWindowController: NSWindowController, NSWindowDelegate {
  let session: ScriptConsoleSession
  private let onClose: () -> Void
  private lazy var testingFieldEditor = TestingClipboardFieldEditor()

  init(session: ScriptConsoleSession, onClose: @escaping () -> Void) {
    self.session = session
    self.onClose = onClose
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 720, height: 460),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    super.init(window: window)
    window.title = session.command.displayTitle
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 640, height: 400)
    window.contentViewController = NSHostingController(rootView: ScriptConsoleView(session: session))
    window.delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
    AppDelegate.isTesting ? testingFieldEditor : nil
  }

  func windowDidBecomeKey(_ notification: Notification) {
    if let window { focusPopupSearchField(in: window) }
  }

  func windowWillClose(_ notification: Notification) {
    session.stop()
    onClose()
  }
}
