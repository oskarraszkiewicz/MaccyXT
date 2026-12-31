import AppKit
import KeyboardShortcuts
import SwiftUI

private extension Snippet {
  var shortcut: KeyboardShortcuts.Shortcut? {
    KeyboardShortcuts.Shortcut(name: QuickSearchConfigurationStore.shortcutName(for: Self.configurationID(id)))
  }
}

struct SnippetsSettingsPane: View {
  @State private var store: SnippetStore
  @State private var selection = Set<UUID>()
  @State private var editedSnippet: Snippet?

  init(store: SnippetStore = .shared) {
    _store = State(initialValue: store)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: PreferencesLayout.listSpacing) {
      List(store.snippets, selection: $selection) { snippet in
        SnippetSettingsRow(snippet: snippet)
          .tag(snippet.id)
          .contextMenu {
            Button("Edit…") { editedSnippet = snippet }
            Button("Delete", role: .destructive) {
              delete([snippet.id])
              selection.remove(snippet.id)
            }
          }
      }
      .listStyle(.bordered)
      .overlay {
        if store.snippets.isEmpty {
          ContentUnavailableView("No Snippets", systemImage: "text.badge.plus")
            .allowsHitTesting(false)
        }
      }

      PreferencesListActions(selectionCount: selection.count) {
        delete(selection)
        selection.removeAll()
      } onEdit: {
        guard let id = selection.first, let snippet = store.snippet(id: id) else { return }
        editedSnippet = snippet
      } add: {
        Button("Add snippet", systemImage: "plus") {
          editedSnippet = Snippet(name: "", content: "")
        }
        .help("Add snippet")
      }
    }
    .padding(PreferencesLayout.inset)
    .preferencesViewport(upTo: 440)
    .sheet(item: $editedSnippet) { snippet in
      SnippetEditorView(snippet: snippet) { saved, shortcut in
        AppState.shared.quickSearch.updateSnippetShortcut(saved.id, shortcut: shortcut)
        store.save(saved)
        if !AppState.shared.popup.isClosed() { AppState.shared.quickSearch.refresh() }
        editedSnippet = nil
      } onCancel: {
        editedSnippet = nil
      }
    }
  }

  private func delete(_ ids: Set<UUID>) {
    for id in ids {
      QuickSearchConfigurationStore.shared.removeConfiguration(identifier: Snippet.configurationID(id))
    }
    store.delete(ids: ids)
    if !AppState.shared.popup.isClosed() { AppState.shared.quickSearch.refresh() }
  }
}

struct SnippetSettingsRow: View {
  let snippet: Snippet
  private let shortcut: String?

  init(snippet: Snippet) {
    self.snippet = snippet
    shortcut = snippet.shortcut?.description
  }

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "text.quote")
        .font(.system(size: 22))
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(snippet.name)
          .font(.headline)
          .lineLimit(1)
        Text(snippet.content)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .truncationMode(.tail)
      }
      Spacer(minLength: 0)
      if let shortcut {
        Text(verbatim: shortcut)
          .foregroundStyle(.secondary)
          .fixedSize()
      }
    }
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }
}

private struct SnippetEditorView: View {
  @State private var snippet: Snippet
  @State private var pendingShortcut: KeyboardShortcuts.Shortcut?
  let onSave: (Snippet, KeyboardShortcuts.Shortcut?) -> Void
  let onCancel: () -> Void

  init(snippet: Snippet, onSave: @escaping (Snippet, KeyboardShortcuts.Shortcut?) -> Void,
       onCancel: @escaping () -> Void) {
    _snippet = State(initialValue: snippet)
    _pendingShortcut = State(initialValue: snippet.shortcut)
    self.onSave = onSave
    self.onCancel = onCancel
  }

  var body: some View {
    PreferencesEditor(title: "Snippet", width: 620, contentHeight: 390) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Name").font(.headline)
        TextField("", text: $snippet.name)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel(Text("Name"))
      }
      LabeledContent("Shortcut") {
        ShortcutRecorder(shortcut: $pendingShortcut)
      }
      Text("Text").font(.headline)
      TextEditor(text: $snippet.content)
        .font(.system(.body, design: .monospaced))
        .frame(height: 175)
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
        .accessibilityLabel(Text("Text"))
      VStack(alignment: .leading, spacing: 4) {
        Text("Add fields in double braces. Fill them in when inserting the snippet.")
        Text(verbatim: "{{name}}   {{notes:textarea}}   {{status:select|New|Done}}")
          .monospaced()
        Text(verbatim: "{{due:date}}   {{done:checkbox}}   {{clipboard}}")
          .monospaced()
      }
      .font(.callout)
      .foregroundStyle(.secondary)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
    } actions: {
      DialogActions(
        primary: "Save",
        canSubmit: !snippet.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !snippet.content.isEmpty,
        onCancel: onCancel
      ) { onSave(snippet, pendingShortcut) }
    }
  }
}

struct SnippetInsertionView: View {
  let clipboard: String
  let scriptOutputs: [String: String]
  let onInsert: (String) -> Void
  let onCancel: () -> Void

  @State private var values: [String: String]
  @FocusState private var focusedField: String?
  private let template: SnippetTemplate

  init(
    template: SnippetTemplate,
    clipboard: String,
    scriptOutputs: [String: String] = [:],
    onInsert: @escaping (String) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.template = template
    self.clipboard = clipboard
    self.scriptOutputs = scriptOutputs
    self.onInsert = onInsert
    self.onCancel = onCancel
    _values = State(initialValue: Dictionary(uniqueKeysWithValues: template.fields.map { ($0.name, $0.defaultValue) }))
  }

  var body: some View {
    let rendered = template.render(values: values, clipboard: clipboard, scriptOutputs: scriptOutputs)
    VStack(alignment: .leading, spacing: 12) {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(template.fields) { field in
              fieldView(field)
                .id(field.id)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(4)
        }
        .defaultFocus($focusedField, template.fields.first?.id)
        .onChange(of: focusedField) {
          if let focusedField { proxy.scrollTo(focusedField) }
        }
      }

      GroupBox("Preview") {
        let preview = Text(rendered)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
        ViewThatFits(in: .vertical) {
          preview
          ScrollView { preview }
        }
        .frame(maxHeight: 80, alignment: .topLeading)
      }
      .layoutPriority(1)

      DialogActions(primary: "Insert", canSubmit: !rendered.isEmpty, onCancel: onCancel) {
        onInsert(rendered)
      }
    }
    .padding(16)
    .frame(minWidth: 380, idealWidth: 520, minHeight: 350, idealHeight: 420)
  }

  @ViewBuilder
  private func fieldView(_ field: SnippetField) -> some View {
    switch field.kind {
    case .text:
      VStack(alignment: .leading, spacing: 5) {
        Text(field.name).font(.headline)
        TextField("", text: binding(for: field.name))
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel(Text(field.name))
          .focused($focusedField, equals: field.id)
      }
    case .textArea:
      VStack(alignment: .leading, spacing: 5) {
        Text(field.name).font(.headline)
        TextEditor(text: binding(for: field.name))
          .frame(height: 80)
          .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
          .accessibilityLabel(Text(field.name))
          .focused($focusedField, equals: field.id)
      }
    case .checkbox:
      Toggle(field.name, isOn: Binding(
        get: { values[field.name]?.lowercased() == "true" },
        set: { values[field.name] = $0 ? "true" : "false" }
      ))
      .focused($focusedField, equals: field.id)
    case .date:
      DatePicker(field.name, selection: dateBinding(for: field.name), displayedComponents: .date)
        .focused($focusedField, equals: field.id)
    case .select(let options):
      Picker(field.name, selection: binding(for: field.name)) {
        ForEach(options, id: \.self) { Text($0).tag($0) }
      }
      .focused($focusedField, equals: field.id)
    }
  }

  private func binding(for name: String) -> Binding<String> {
    Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
  }

  private func dateBinding(for name: String) -> Binding<Date> {
    Binding(
      get: { LocalISODate.parse(values[name] ?? "") ?? Date() },
      set: { values[name] = LocalISODate.string(from: $0) }
    )
  }
}

@MainActor
private func makeSnippetWindow(title: String) -> NSWindow {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
    styleMask: [.titled, .closable, .resizable],
    backing: .buffered,
    defer: false
  )
  window.title = title
  window.isReleasedWhenClosed = false
  return window
}

@MainActor
final class SnippetInsertionWindowController: NSWindowController, NSWindowDelegate {
  private let onClose: () -> Void
  let targetApplication: NSRunningApplication?

  init(
    snippet: Snippet,
    clipboard: String,
    scriptOutputs: [String: String] = [:],
    targetApplication: NSRunningApplication?,
    onClose: @escaping () -> Void
  ) {
    self.onClose = onClose
    self.targetApplication = targetApplication
    let window = makeSnippetWindow(title: snippet.name)
    super.init(window: window)
    window.contentViewController = NSHostingController(rootView: SnippetInsertionView(
      template: SnippetTemplate(snippet.content),
      clipboard: clipboard,
      scriptOutputs: scriptOutputs,
      onInsert: { [weak self] text in self?.insert(text) },
      onCancel: { [weak self] in self?.close() }
    ))
    window.delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func insert(_ text: String) {
    Clipboard.shared.pasteText(text, targetApplication: targetApplication) { close() }
  }

  func windowWillClose(_ notification: Notification) {
    onClose()
  }
}

@MainActor
final class DynamicLinkWindowController: NSWindowController, NSWindowDelegate {
  private let onClose: () -> Void

  init(
    title: String, template: SnippetTemplate, clipboard: String,
    scriptOutputs: [String: String] = [:], onClose: @escaping () -> Void
  ) {
    self.onClose = onClose
    let window = makeSnippetWindow(title: title)
    super.init(window: window)
    window.contentViewController = NSHostingController(rootView: SnippetInsertionView(
      template: template,
      clipboard: clipboard,
      scriptOutputs: scriptOutputs,
      onInsert: { [weak window] value in
        guard let url = URL(string: value) else { return }
        window?.close()
        NSWorkspace.shared.open(url)
      },
      onCancel: { [weak window] in window?.close() }
    ))
    window.delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func windowWillClose(_ notification: Notification) { onClose() }
}
