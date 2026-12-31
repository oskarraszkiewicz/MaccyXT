import AppKit
import KeyboardShortcuts
import SwiftUI

struct QuickSearchConfigurationView: View {
  let result: QuickSearchResult
  let onClose: () -> Void

  @State private var alias: String
  @State private var keywords: String
  @State private var isIgnored: Bool
  @State private var isPinned: Bool
  @State private var pendingShortcut: KeyboardShortcuts.Shortcut?

  private let shortcutName: KeyboardShortcuts.Name

  @MainActor
  init(result: QuickSearchResult, onClose: @escaping () -> Void) {
    self.result = result
    self.onClose = onClose

    let identifier = result.configurationIdentifier!
    let configuration = QuickSearchConfigurationStore.shared.configuration(for: identifier)
    let shortcutName = QuickSearchConfigurationStore.shortcutName(for: identifier)
    self.shortcutName = shortcutName
    _alias = State(initialValue: configuration.alias)
    _keywords = State(initialValue: configuration.keywords.joined(separator: ", "))
    _isIgnored = State(initialValue: configuration.isIgnored)
    _isPinned = State(initialValue: AppState.shared.quickSearch.isPinned(result))
    _pendingShortcut = State(initialValue: KeyboardShortcuts.Shortcut(name: shortcutName))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(result.title)
        .font(.headline)
        .lineLimit(1)

      Text(result.subtitle)
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(2)

      Form {
        TextField("Alias", text: $alias)
        TextField("Keywords (comma separated)", text: $keywords)
        Toggle("Ignore in search", isOn: $isIgnored)
        Toggle("Pinned", isOn: $isPinned)

        LabeledContent("Shortcut") {
          ShortcutRecorder(shortcut: $pendingShortcut)
        }
      }

      DialogActions(primary: "Save", onCancel: onClose, onSubmit: save)
    }
    .padding(20)
    .frame(width: 440)
  }

  private func save() {
    guard let identifier = result.configurationIdentifier else { return }
    QuickSearchConfigurationStore.shared.update(
      identifier: identifier,
      alias: alias,
      keywords: keywords.split(whereSeparator: { $0 == "," || $0 == "\n" }).map(String.init),
      isIgnored: isIgnored
    )
    AppState.shared.quickSearch.setPinned(isPinned, for: result)
    shortcutName.shortcut = pendingShortcut
    AppState.shared.quickSearch.updateShortcut(for: result, shortcut: pendingShortcut)
    AppState.shared.quickSearch.refresh()
    onClose()
  }
}

struct ShortcutRecorder: NSViewRepresentable {
  @Binding var shortcut: KeyboardShortcuts.Shortcut?

  init(shortcut: Binding<KeyboardShortcuts.Shortcut?>) {
    _shortcut = shortcut
  }

  init(for name: KeyboardShortcuts.Name, onChange: @escaping (KeyboardShortcuts.Shortcut?) -> Void = { _ in }) {
    _shortcut = Binding(get: { name.shortcut }, set: { value in
      name.shortcut = value
      onChange(value)
    })
  }

  func makeNSView(context: Context) -> ShortcutRecorderButton {
    let button = ShortcutRecorderButton()
    button.onChange = { shortcut = $0 }
    button.shortcut = shortcut
    return button
  }

  func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
    button.onChange = { shortcut = $0 }
    if !button.isRecording, button.shortcut != shortcut {
      button.shortcut = shortcut
    }
  }
}

final class ShortcutRecorderButton: NSButton {
  var onChange: ((KeyboardShortcuts.Shortcut?) -> Void)?
  var shortcut: KeyboardShortcuts.Shortcut? {
    didSet { updateTitle() }
  }

  private(set) var isRecording = false
  private var monitor: Any?

  override var acceptsFirstResponder: Bool { true }

  override var intrinsicContentSize: NSSize {
    var size = super.intrinsicContentSize
    size.width = max(size.width, 130)
    return size
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    bezelStyle = .rounded
    setButtonType(.momentaryPushIn)
    target = self
    action = #selector(startRecording)
    updateTitle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  @objc private func startRecording() {
    guard !isRecording else { return }

    isRecording = true
    title = String(localized: "Press shortcut")

    // Install the monitor before asking AppKit for focus. This avoids losing
    // the first key event while the button becomes the first responder.
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown, .leftMouseDown, .rightMouseDown]
    ) { [weak self] event in
      guard let self else { return event }

      if event.type == .keyDown {
        return self.capture(event) ? nil : event
      }

      if !self.isInside(event) {
        self.stopRecording()
      }
      return event
    }

    window?.makeFirstResponder(self)
  }

  override func keyDown(with event: NSEvent) {
    if isRecording {
      _ = capture(event)
    } else {
      super.keyDown(with: event)
    }
  }

  private func capture(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .numericPad])

    if event.keyCode == 53, modifiers.isEmpty {
      stopRecording()
      return true
    }

    if event.specialKey == .delete || event.specialKey == .deleteForward || event.specialKey == .backspace,
       modifiers.isEmpty {
      shortcut = nil
      onChange?(nil)
      stopRecording()
      return true
    }

    let hasModifier = !modifiers.subtracting(.shift).isEmpty
    let isFunctionKey = [
      NSEvent.SpecialKey.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10,
      .f11, .f12, .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20
    ].contains(event.specialKey)
    guard (hasModifier || isFunctionKey),
          let shortcut = KeyboardShortcuts.Shortcut(event: event) else {
      NSSound.beep()
      return true
    }

    self.shortcut = shortcut
    onChange?(shortcut)
    stopRecording()
    return true
  }

  private func isInside(_ event: NSEvent) -> Bool {
    guard window != nil else { return false }
    let point = convert(event.locationInWindow, from: nil)
    return bounds.insetBy(dx: -3, dy: -3).contains(point)
  }

  private func stopRecording() {
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
    isRecording = false
    updateTitle()
  }

  private func updateTitle() {
    title = shortcut?.description ?? String(localized: "Record Shortcut")
  }

  deinit {
    if let monitor {
      NSEvent.removeMonitor(monitor)
    }
  }
}

@MainActor
final class QuickSearchConfigurationWindowController: NSWindowController, NSWindowDelegate {
  private let onClose: () -> Void

  init(result: QuickSearchResult, onClose: @escaping () -> Void) {
    self.onClose = onClose

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 440, height: 300),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    window.title = String(localized: "Properties")
    window.isReleasedWhenClosed = false
    super.init(window: window)
    window.delegate = self
    window.contentViewController = NSHostingController(
      rootView: QuickSearchConfigurationView(result: result) { [weak self] in
        self?.close()
      }
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func windowWillClose(_ notification: Notification) {
    onClose()
  }
}
