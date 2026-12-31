import AppKit
import KeyboardShortcuts
import SwiftUI

struct ScriptCommandsSettingsPane: View {
  @State private var store = ScriptCommandStore.shared
  @State private var selection = Set<UUID>()
  @State private var editedCommand: ScriptCommand?

  var body: some View {
    VStack(alignment: .leading, spacing: PreferencesLayout.listSpacing) {
      List(store.commands, selection: $selection) { command in
        HStack(spacing: 10) {
          Image(systemName: "terminal")
            .font(.title2)
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text(command.displayTitle).font(.headline).lineLimit(1)
            Text(command.executable).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 4)
          if command.isTextTransformer {
            Image(systemName: "text.badge.checkmark")
              .foregroundStyle(.secondary)
              .help("Available in clipboard history as a text transformer")
          }
          if command.isPinned { Image(systemName: "pin.fill").foregroundStyle(.secondary) }
          if command.hasShortcut { Image(systemName: "keyboard").foregroundStyle(.secondary) }
        }
        .padding(.vertical, 4)
        .tag(command.id)
        .contextMenu {
          Button("Edit…") { editedCommand = command }
          Button("Delete", role: .destructive) { store.delete(ids: [command.id]) }
        }
      }
      .listStyle(.bordered)
      .overlay {
        if store.commands.isEmpty {
          ContentUnavailableView(
            "No Script Commands",
            systemImage: "terminal",
            description: Text("Script Trust Notice")
          )
          .allowsHitTesting(false)
        }
      }

      PreferencesListActions(selectionCount: selection.count) {
        store.delete(ids: selection)
        selection.removeAll()
        AppState.shared.quickSearch.refresh()
      } onEdit: {
        guard let id = selection.first else { return }
        editedCommand = store.command(id: id)
      } add: {
        Button("Add Script Command", systemImage: "plus", action: addCommand)
          .help("Add Script Command")
      }
    }
    .padding(PreferencesLayout.inset)
    .preferencesViewport(upTo: 440)
    .sheet(item: $editedCommand) { command in
      ScriptCommandEditor(command: command) { editedCommand = nil }
    }
  }

  private func addCommand() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    editedCommand = ScriptCommand(name: url.deletingPathExtension().lastPathComponent, executable: url.path)
  }
}

private struct ScriptCommandEditor: View {
  @State private var command: ScriptCommand
  @State private var arguments: String
  @State private var keywords: String
  @State private var pendingShortcut: KeyboardShortcuts.Shortcut?
  let onClose: () -> Void

  init(command: ScriptCommand, onClose: @escaping () -> Void) {
    _command = State(initialValue: command)
    _arguments = State(initialValue: command.arguments.joined(separator: "\n"))
    _keywords = State(initialValue: command.keywords.joined(separator: ", "))
    let shortcut = KeyboardShortcuts.Shortcut(name: command.shortcutName)
    _pendingShortcut = State(initialValue: shortcut)
    self.onClose = onClose
  }

  var body: some View {
    PreferencesEditor(title: "Script Command", width: 600, contentHeight: 405) {
      Form {
        TextField("Name", text: $command.name)
        TextField("Alias", text: $command.alias)
        TextField("Executable", text: $command.executable)
        LabeledContent("Arguments") {
          TextEditor(text: $arguments)
            .font(.system(.body, design: .monospaced))
            .frame(height: 78)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
            .accessibilityLabel(Text("Arguments"))
        }
        TextField("Keywords (comma separated)", text: $keywords)
        Toggle("Pinned", isOn: $command.isPinned)
        Toggle("Use as Text Transformer", isOn: $command.isTextTransformer)
        LabeledContent("Shortcut") {
          ShortcutRecorder(shortcut: $pendingShortcut)
        }
      }
      .formStyle(.columns)

      VStack(alignment: .leading, spacing: 6) {
        Text("Script Arguments Help")
        if command.isTextTransformer {
          Text("Text Transformer Help")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    } actions: {
      DialogActions(primary: "Save", canSubmit: canSave, onCancel: onClose, onSubmit: save)
    }
  }

  private var canSave: Bool {
    !command.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !command.executable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func save() {
    command.updateArguments(fromEditorText: arguments)
    command.keywords = keywords.split(whereSeparator: { $0 == "," || $0 == "\n" }).map(String.init)
    command.shortcutName.shortcut = pendingShortcut
    command.hasShortcut = pendingShortcut != nil
    ScriptCommandStore.shared.save(command)
    AppState.shared.quickSearch.scriptCommandsDidChange()
    onClose()
  }
}
