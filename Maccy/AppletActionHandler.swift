import AppKit
import Foundation

/// Resolve only visible actions, by identity rather than position. History
/// and Shortcuts can both be reordered while Studio's menu is open.
@MainActor
final class AppletActionHandler {
  static let shared = AppletActionHandler()

  private let clipboard: Clipboard
  private let history: History

  init(clipboard: Clipboard = .shared, history: History = .shared) {
    self.clipboard = clipboard
    self.history = history
  }

  /// Returns false when the action ID is not one MaccyXT published.
  @discardableResult
  func perform(_ actionID: String) -> Bool {
    guard MenuBarStudio.isEnabled,
          AppletPublisher.shared.publishedActionIDs.contains(actionID) else { return false }
    if let action = AppletAction(rawValue: actionID) {
      perform(action)
      return true
    }
    guard let (kind, value) = Self.split(actionID) else { return false }
    switch kind {
    case "paste-history", "paste-pinned":
      guard let item = Self.historyItem(kind: kind, value: value, in: history.all) else { return false }
      paste(item)
    case "snippet":
      guard let id = UUID(uuidString: value), let snippet = SnippetStore.shared.snippet(id: id) else { return false }
      AppState.shared.openSnippet(id: snippet.id)
    case "script":
      guard let id = UUID(uuidString: value), let command = ScriptCommandStore.shared.command(id: id) else {
        return false
      }
      AppState.shared.openScriptConsole(command)
    case "shortcut":
      guard let name = AppletPublisher.shared.shortcutNames[actionID],
            AppleShortcutsStore.shared.names.contains(name) else { return false }
      AppleShortcutsStore.shared.run(name)
    default:
      return false
    }
    return true
  }

  static func historyItem(kind: String, value: String, in items: [HistoryItemDecorator]) -> HistoryItem? {
    guard kind == "paste-history" || kind == "paste-pinned", let id = UUID(uuidString: value) else { return nil }
    return items.first {
      $0.id == id && !$0.item.isDeleted && $0.isPinned == (kind == "paste-pinned")
    }?.item
  }

  static func split(_ actionID: String) -> (kind: String, value: String)? {
    for kind in ["paste-history", "paste-pinned", "snippet", "script", "shortcut"]
      where actionID.hasPrefix(kind + "-") {
      let value = String(actionID.dropFirst(kind.count + 1))
      return value.isEmpty ? nil : (kind, value)
    }
    return nil
  }

  private func perform(_ action: AppletAction) {
    let state = AppState.shared
    switch action {
    case .openHistory:
      if !state.popup.isClosed() { state.popup.close() }
      state.popup.open(height: state.popup.height)
    case .openQuickSearch:
      if !state.popup.isClosed() { state.popup.close() }
      state.popup.handleShortcut(.quickSearch)
    case .openSettings:
      state.popup.close()
      state.openPreferences()
    }
  }

  private func paste(_ item: HistoryItem) {
    let target = AppState.shared.insertionTargetApplication
    AppState.shared.popup.close()
    Task { @MainActor [clipboard] in
      guard await clipboard.copyForSelection(item), let target else { return }
      clipboard.paste(force: true, targetApplication: target)
    }
  }
}
