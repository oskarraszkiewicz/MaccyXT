import AppKit
import Defaults
import KeyboardShortcuts
import SwiftUI

struct QuickSearchItemsSettingsPane: View {
  @State private var store = QuickSearchConfigurationStore.shared
  @State private var selection = Set<String>()
  @State private var draft: QuickSearchItemDraft?
  @State private var addingApplet = false
  @State private var newAppletID = ""

  var body: some View {
    let ignoredResults = store.ignoredResults
    VStack(alignment: .leading, spacing: PreferencesLayout.listSpacing) {
      if MenuBarStudio.isAvailable {
        Toggle("Publish MaccyXT menu for MenuBar Studio", isOn: Binding(
          get: { Defaults[.publishApplet] },
          set: { Defaults[.publishApplet] = $0 }
        ))
        Text("Publish Applet Help")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      List(selection: $selection) {
        if !store.customURLs.isEmpty {
          Section("Custom Items") {
            ForEach(store.customURLs, id: \.absoluteString) { url in
              itemRow(url)
                .tag(url.absoluteString)
                .contextMenu {
                  Button("Edit…") { draft = QuickSearchItemDraft(url: url) }
                  Button("Delete", role: .destructive) { delete([url]) }
                }
            }
          }
        }

        if !store.appletIDs.isEmpty {
          Section("Quick Search Applet Sources") {
            ForEach(store.appletIDs, id: \.self) { id in
              HStack {
                Label(id, systemImage: "square.stack").lineLimit(1)
                Spacer(minLength: 4)
                Button("Remove") {
                  store.removeApplet(id)
                  AppState.shared.quickSearch.refresh()
                }
                .fixedSize()
              }
            }
          }
        }

        if !ignoredResults.isEmpty {
          Section("Ignored Results") {
            ForEach(ignoredResults, id: \.identifier) { result in
              HStack {
                Label(result.title, systemImage: "eye.slash")
                  .lineLimit(1)
                Spacer(minLength: 4)
                stopIgnoringButton(for: result.identifier)
                  .fixedSize()
              }
              .contextMenu {
                stopIgnoringButton(for: result.identifier)
              }
            }
          }
        }
      }
      .listStyle(.bordered)
      .buttonStyle(.bordered)
      .controlSize(.regular)
      .overlay {
        if store.customURLs.isEmpty && ignoredResults.isEmpty && store.appletIDs.isEmpty {
          ContentUnavailableView("No Quick Search Items", systemImage: "magnifyingglass.circle")
            .allowsHitTesting(false)
        }
      }

      PreferencesListActions(selectionCount: selection.count) {
        delete(store.customURLs.filter { selection.contains($0.absoluteString) })
      } onEdit: {
        guard let url = store.customURLs.first(where: { selection.contains($0.absoluteString) }) else { return }
        draft = QuickSearchItemDraft(url: url)
      } add: {
        Menu("Add Quick Search item", systemImage: "plus") {
          Button("File, Folder, or Application…", action: chooseFiles)
          Button("Website or URL…") { draft = QuickSearchItemDraft(url: nil) }
          Button("Quick Search Add Applet Source") {
            newAppletID = ""
            addingApplet = true
          }
          .disabled(store.appletIDs.count >= AppletDocument.maximumSources)
        }
        .help("Add Quick Search item")
      }
    }
    .padding(PreferencesLayout.inset)
    .preferencesViewport(upTo: 440)
    .sheet(item: $draft) { draft in
      QuickSearchItemEditor(draft: draft) {
        self.draft = nil
      }
    }
    .sheet(isPresented: $addingApplet) {
      PreferencesEditor(title: "Quick Search Add Applet Source", width: 540) {
        TextField("Quick Search Applet ID", text: $newAppletID)
        Text("Quick Search Applet Help")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      } actions: {
        DialogActions(
          primary: "Quick Search Enable Applet Source",
          canSubmit: store.canAddApplet(appletID),
          onCancel: { addingApplet = false }
        ) {
          store.addApplet(appletID)
          AppState.shared.quickSearch.refresh()
          addingApplet = false
        }
      }
    }
  }

  private var appletID: String {
    newAppletID.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func stopIgnoringButton(for identifier: String) -> some View {
    Button("Stop Ignoring") {
      store.setIgnored(false, identifier: identifier)
      AppState.shared.quickSearch.refresh()
    }
  }

  private func itemRow(_ url: URL) -> some View {
    HStack(spacing: 10) {
      Image(nsImage: icon(for: url))
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: 28, height: 28)
      VStack(alignment: .leading, spacing: 2) {
        Text(store.displayTitle(for: url)).font(.headline).lineLimit(1)
        Text(url.isFileURL ? url.path : url.absoluteString)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 4)
      if let shortcut = KeyboardShortcuts.Shortcut(
        name: QuickSearchConfigurationStore.shortcutName(for: url)
      ) {
        HStack(spacing: 4) {
          Image(systemName: "keyboard")
          Text(shortcut.description)
            .monospaced()
        }
        .fixedSize()
        .foregroundStyle(.secondary)
        .accessibilityLabel(Text("Global keyboard shortcut: \(shortcut.description)"))
      }
    }
    .padding(.vertical, 4)
  }

  private func icon(for url: URL) -> NSImage {
    if url.isFileURL { return NSWorkspace.shared.icon(forFile: url.path) }
    return NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage()
  }

  private func chooseFiles() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.resolvesAliases = true
    guard panel.runModal() == .OK else { return }

    if panel.urls.count == 1 {
      draft = QuickSearchItemDraft(url: panel.urls[0])
    } else {
      store.addCustomURLs(panel.urls)
      AppState.shared.quickSearch.customEntriesDidChange()
    }
  }

  private func delete(_ urls: [URL]) {
    store.removeCustomURLs(Set(urls))
    selection.subtract(urls.map(\.absoluteString))
    AppState.shared.quickSearch.customEntriesDidChange()
  }
}

private struct QuickSearchItemDraft: Identifiable {
  let id = UUID()
  let originalURL: URL?

  init(url: URL?) {
    originalURL = url
  }
}

private struct QuickSearchItemEditor: View {
  let draft: QuickSearchItemDraft
  let onClose: () -> Void

  @State private var location: String
  @State private var alias: String
  @State private var keywords: String
  @State private var isPinned: Bool
  @State private var pendingShortcut: KeyboardShortcuts.Shortcut?

  init(draft: QuickSearchItemDraft, onClose: @escaping () -> Void) {
    self.draft = draft
    self.onClose = onClose
    let configuration = draft.originalURL.map(QuickSearchConfigurationStore.shared.configuration(for:))
    _location = State(initialValue: draft.originalURL.map { $0.isFileURL ? $0.path : $0.absoluteString } ?? "")
    _alias = State(initialValue: configuration?.alias ?? "")
    _keywords = State(initialValue: configuration?.keywords.joined(separator: ", ") ?? "")
    _isPinned = State(initialValue: configuration?.isPinned ?? false)
    let shortcut = draft.originalURL.flatMap {
      KeyboardShortcuts.Shortcut(name: QuickSearchConfigurationStore.shortcutName(for: $0))
    }
    _pendingShortcut = State(initialValue: shortcut)
  }

  private var resolvedURL: URL? {
    let value = location.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return nil }
    if value.hasPrefix("/") { return URL(fileURLWithPath: value) }
    if let url = URL(string: value), url.scheme != nil { return url }
    return URL(string: "https://\(value)")
  }

  var body: some View {
    PreferencesEditor(
      title: draft.originalURL == nil ? "Add Quick Search Item" : "Edit Quick Search Item",
      width: 540,
      contentHeight: 230
    ) {
      Form {
        TextField("File path, website, or URL", text: $location)
          .disabled(draft.originalURL != nil)
        TextField("Alias", text: $alias)
        TextField("Keywords (comma separated)", text: $keywords)
        Toggle("Pinned", isOn: $isPinned)

        if let url = resolvedURL {
          LabeledContent("Shortcut") {
            ShortcutRecorder(shortcut: $pendingShortcut)
          }
          .id(url.absoluteString)
        }
      }
      .formStyle(.columns)

      if resolvedURL?.isFileURL != true {
        Text("URL Template Help")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    } actions: {
      DialogActions(primary: "Save", canSubmit: resolvedURL != nil, onCancel: cancel, onSubmit: save)
    }
  }

  private func save() {
    guard let url = resolvedURL else { return }
    let store = QuickSearchConfigurationStore.shared
    store.addCustomURL(url)
    store.update(
      for: url,
      alias: alias,
      keywords: keywords.split(whereSeparator: { $0 == "," || $0 == "\n" }).map(String.init),
      isIgnored: false
    )
    store.setPinned(isPinned, for: url)
    QuickSearchConfigurationStore.shortcutName(for: url).shortcut = pendingShortcut
    AppState.shared.quickSearch.updateShortcut(for: url, shortcut: pendingShortcut)
    AppState.shared.quickSearch.customEntriesDidChange()
    onClose()
  }

  private func cancel() {
    onClose()
  }
}
