import SwiftUI

// AppKit's default field editor always uses the system pasteboard. In test
// windows, route editing commands to the same isolated board as Clipboard.
@MainActor
final class TestingClipboardFieldEditor: NSTextView {
  init() {
    let storage = NSTextStorage()
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    container.widthTracksTextView = true
    super.init(frame: .zero, textContainer: container)
    isFieldEditor = true
    isRichText = false
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
  }

  override func copy(_ sender: Any?) {
    guard selectedRange().length > 0 else { return }
    let board = Clipboard.applicationPasteboard
    board.clearContents()
    board.setString((string as NSString).substring(with: selectedRange()), forType: .string)
  }

  override func cut(_ sender: Any?) {
    guard isEditable, selectedRange().length > 0 else { return }
    copy(sender)
    insertText("", replacementRange: selectedRange())
  }

  override func paste(_ sender: Any?) {
    guard isEditable, let text = Clipboard.applicationPasteboard.string(forType: .string) else { return }
    insertText(text, replacementRange: selectedRange())
  }

  override func pasteAsPlainText(_ sender: Any?) {
    paste(sender)
  }

  override func pasteAsRichText(_ sender: Any?) {
    paste(sender)
  }

  override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
    guard let action = item.action else { return false }
    switch NSStringFromSelector(action) {
    case "paste:", "pasteAsPlainText:", "pasteAsRichText:":
      return isEditable && Clipboard.applicationPasteboard.string(forType: .string) != nil
    case "copy:":
      return selectedRange().length > 0
    case "cut:":
      return isEditable && selectedRange().length > 0
    default:
      return super.validateUserInterfaceItem(item)
    }
  }
}

@MainActor
func disableTextReplacementsInActiveFieldEditor() {
  guard let fieldEditor = NSApp.keyWindow?.fieldEditor(false, for: nil) as? NSTextView else { return }
  fieldEditor.isAutomaticTextReplacementEnabled = false
}

/// Focus the native input after the panel is key, including when SwiftUI keeps
/// its focus binding set across a close/reopen or replaces an input on mode change.
@MainActor
@discardableResult
func focusPopupSearchField(in window: NSWindow) -> Bool {
  guard let content = window.contentView else { return false }
  content.layoutSubtreeIfNeeded()
  func searchField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable, field.isEnabled {
      return field
    }
    return view.subviews.lazy.compactMap { searchField(in: $0) }.first
  }
  guard let field = searchField(in: content) else { return false }
  // Repeated activation/attachment notifications must not resign and restart
  // an already focused editor, which can feed back into SwiftUI's focus state.
  if let editor = field.currentEditor() as? NSTextView, window.firstResponder === editor {
    editor.isAutomaticTextReplacementEnabled = false
    return true
  }
  guard window.makeFirstResponder(field) else { return false }
  (window.fieldEditor(false, for: field) as? NSTextView)?.isAutomaticTextReplacementEnabled = false
  return true
}

/// Conditional SwiftUI content may attach after the panel's key notification.
/// Request focus when the input actually joins that window, not after a timer.
private struct PopupSearchInputAttachment: NSViewRepresentable {
  func makeNSView(context: Context) -> AttachmentView { AttachmentView() }
  func updateNSView(_ view: AttachmentView, context: Context) {}

  final class AttachmentView: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, let window, self.window === window, window.isKeyWindow, window.isVisible else { return }
        focusPopupSearchField(in: window)
      }
    }
  }
}

extension View {
  func focusOnPopupAttachment() -> some View {
    background(PopupSearchInputAttachment().frame(width: 0, height: 0))
  }
}

struct SearchFieldView: View {
  var placeholder: LocalizedStringKey
  @Binding var query: String
  @FocusState.Binding var searchFocused: Bool

  @Environment(AppState.self) private var appState
  @Environment(\.integrationTheme) private var theme

  var body: some View {
    let style = theme?.search
    ZStack {
      RoundedRectangle(cornerRadius: style?.cornerRadius ?? Popup.cornerRadius, style: .continuous)
        .fill(style?.background?.color ?? Color.secondary.opacity(0.1))
        .frame(height: max(23, (style?.fontSize ?? 0) + 8))

      HStack {
        Image(systemName: "magnifyingglass")
          .frame(width: 11, height: 11)
          .padding(.leading, 5)
          .foregroundColor(theme?.palette?.secondaryText?.color)
          .opacity(0.8)
          .accessibilityHidden(true)

        TextField(placeholder, text: $query)
          .focused($searchFocused)
          .focusOnPopupAttachment()
          .disableAutocorrection(true)
          .lineLimit(1)
          .textFieldStyle(.plain)
          .font(integrationFont(size: style?.fontSize, weight: style?.fontWeight, design: style?.fontDesign))
          .foregroundStyle(theme?.searchText?.color ?? .primary)
          .onSubmit {
            appState.select(flags: .currentModifierFlags)
          }

        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .frame(width: 23, height: 23)
              .contentShape(Rectangle())
              .foregroundColor(theme?.palette?.accent?.color)
          }
          .buttonStyle(.plain)
          .opacity(0.9)
          .accessibilityLabel(Text("search_clear_accessibility_label"))
        }
      }
    }
  }
}
