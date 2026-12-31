import AppKit
import Foundation

/// Publishes MaccyXT's own menu as an Applet API v1 document so MenuBar Studio
/// can display it. This is a one-way snapshot: Studio reads the file, and the
/// user's choice comes back through the integration outbox, never through this
/// file. The publisher never runs commands and never reads clipboard payloads
/// beyond the short titles already shown in MaccyXT's own menu.
@MainActor
final class AppletPublisher {
  static let shared = AppletPublisher(applicationSupport: AppletWire.applicationSupport)

  static let maximumHistoryRows = 8
  static let maximumPinnedRows = 6
  static let maximumSnippetRows = 6
  static let maximumScriptRows = 6
  static let maximumShortcutRows = 4

  private let applicationSupport: URL
  private var pending: Task<Void, Never>?
  private var lastDocument: Data?
  private(set) var publishedActionIDs = Set<String>()
  private(set) var shortcutNames: [String: String] = [:]
  private var observers: [NSObjectProtocol] = []

  init(applicationSupport: URL) {
    self.applicationSupport = applicationSupport
  }

  /// Starts observing history and settings when the user enabled publishing.
  func start() {
    guard MenuBarStudio.isEnabled, observers.isEmpty else { return }
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: History.changedNotification, object: nil,
                                       queue: .main) { [weak self] _ in
      Task { @MainActor in self?.schedule() }
    })
    observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                       queue: .main) { [weak self] _ in
      Task { @MainActor in self?.schedule() }
    })
    observers.append(center.addObserver(forName: MenuBarStudio.sourcesChanged, object: nil,
                                       queue: .main) { [weak self] _ in
      Task { @MainActor in self?.schedule() }
    })
    // The popup may never be opened. Initial loading and later re-sorts
    // notify us once the new order is actually available.
    AppleShortcutsStore.shared.loadIfNeeded()
    Task {
      do { try await History.shared.loadIfNeeded() }
      catch is CancellationError { }
      catch { Storage.shared.report(error) }
    }
    schedule()
  }

  func stop() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    pending?.cancel()
    pending = nil
    shortcutNames.removeAll()
    remove()
  }

  /// Coalesces bursts of history changes into one atomic write.
  private func schedule() {
    guard MenuBarStudio.isEnabled, !observers.isEmpty else { return }
    pending?.cancel()
    pending = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      guard let self, MenuBarStudio.isEnabled, !self.observers.isEmpty else { return }
      self.pending = nil
      self.publish()
    }
  }

  private func publish() {
    do {
      try publish(snapshot: snapshot())
    } catch {
      // Do not accept clicks for stale titles after a failed refresh.
      remove()
    }
  }

  /// Encodes and atomically replaces the published file. Unchanged content is
  /// not rewritten, so Studio's directory watch stays quiet.
  func publish(snapshot: Snapshot) throws {
    let data = try document(snapshot: snapshot)
    guard data != lastDocument else { return }
    guard let document = AppletDocument.decode(data) else { throw CocoaError(.fileWriteInvalidFileName) }
    try write(data)
    lastDocument = data
    publishedActionIDs = Set(document.menuItems.compactMap { row in
      if case .button(_, let id, _) = row { return id }
      return nil
    })
  }

  private func remove() {
    publishedActionIDs.removeAll()
    guard let owned = lastDocument else { return }
    lastDocument = nil
    guard let integrations = openIntegrations(create: false) else { return }
    defer { close(integrations) }
    guard let applets = IntegrationFileReader.openChildDirectory("applets", of: integrations) else { return }
    defer { close(applets) }
    let name = AppletWire.appletID + ".json"
    guard IntegrationFileReader.readFile(name, from: applets, limit: AppletDocument.maximumBytes,
                                         singleLink: true) == owned else { return }
    _ = unlinkat(applets, name, 0)
  }

  // MARK: - Document

  struct Row: Equatable {
    let title: String
    let actionID: String
  }

  /// The menu snapshot, separated from file access for tests.
  struct Snapshot: Equatable {
    var history: [Row] = []
    var pinned: [Row] = []
    var snippets: [Row] = []
    var scripts: [Row] = []
    var shortcuts: [Row] = []

    var isEmpty: Bool { history.isEmpty && pinned.isEmpty && snippets.isEmpty && scripts.isEmpty && shortcuts.isEmpty }
  }

  func snapshot() -> Snapshot {
    var snapshot = Snapshot()
    let historyItems = History.shared.all
    for decorator in historyItems where decorator.isPinned {
      guard snapshot.pinned.count < Self.maximumPinnedRows else { break }
      if let row = Self.historyRow(decorator) {
        snapshot.pinned.append(row)
      }
    }
    for decorator in historyItems where decorator.isUnpinned {
      guard snapshot.history.count < Self.maximumHistoryRows else { break }
      if let row = Self.historyRow(decorator) {
        snapshot.history.append(row)
      }
    }
    for snippet in SnippetStore.shared.snippets {
      guard snapshot.snippets.count < Self.maximumSnippetRows else { break }
      let title = Self.singleLine(snippet.name)
      guard !title.isEmpty else { continue }
      snapshot.snippets.append(Row(title: title, actionID: "snippet-\(snippet.id.uuidString.lowercased())"))
    }
    for command in ScriptCommandStore.shared.commands {
      guard snapshot.scripts.count < Self.maximumScriptRows else { break }
      let title = Self.singleLine(command.displayTitle)
      guard !title.isEmpty else { continue }
      snapshot.scripts.append(Row(title: title, actionID: "script-\(command.id.uuidString.lowercased())"))
    }
    var shortcuts: [String: String] = [:]
    for name in AppleShortcutsStore.shared.names {
      guard snapshot.shortcuts.count < Self.maximumShortcutRows else { break }
      let title = Self.singleLine(name)
      guard !title.isEmpty else { continue }
      let id = shortcutNames.first { $0.value == name }?.key ?? "shortcut-\(UUID().uuidString.lowercased())"
      shortcuts[id] = name
      snapshot.shortcuts.append(Row(title: title, actionID: id))
    }
    shortcutNames = shortcuts
    return snapshot
  }

  static func historyRow(_ decorator: HistoryItemDecorator) -> Row? {
    let title = singleLine(decorator.title)
    guard !title.isEmpty, !decorator.item.isDeleted else { return nil }
    let kind = decorator.isPinned ? "paste-pinned" : "paste-history"
    return Row(title: title, actionID: "\(kind)-\(decorator.id.uuidString.lowercased())")
  }

  static func singleLine(_ value: String) -> String {
    let collapsed = value
      .replacingOccurrences(of: "\r\n", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\t", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    var result = ""
    for scalar in collapsed.unicodeScalars {
      guard !CharacterSet.controlCharacters.contains(scalar), !CharacterSet.newlines.contains(scalar) else { continue }
      guard result.utf8.count + scalar.utf8.count <= 120 else { break }
      result.unicodeScalars.append(scalar)
    }
    return result
  }

  func document() throws -> Data {
    try document(snapshot: snapshot())
  }

  /// Encodes one snapshot as an Applet API v1 document. Separated from the
  /// stores so tests can validate the exact bytes Studio will read.
  func document(snapshot: Snapshot) throws -> Data {
    var rows: [[String: Any]] = []
    let groups = [
      (String(localized: "Applet History"), snapshot.history),
      (String(localized: "Applet Pinned"), snapshot.pinned),
      (String(localized: "Snippets"), snapshot.snippets),
      (String(localized: "Scripts"), snapshot.scripts),
      (String(localized: "Applet Shortcuts"), snapshot.shortcuts)
    ].filter { !$0.1.isEmpty }
    // Reserve the host buttons, one label and separator per section, and
    // at least one action for each later nonempty section.
    var budget = MenuSourceDocument.maximumRows - AppletAction.allCases.count - groups.count * 2
    for (index, group) in groups.enumerated() {
      let entries = group.1.prefix(budget - (groups.count - index - 1))
      rows.append(["type": "label", "title": group.0])
      for entry in entries {
        rows.append(["type": "button", "title": entry.title, "actionID": entry.actionID])
      }
      rows.append(["type": "separator"])
      budget -= entries.count
    }
    rows.append(["type": "button", "title": String(localized: "Applet Open History"), "actionID": AppletAction.openHistory.rawValue])
    rows.append(["type": "button", "title": String(localized: "Quick Search"), "actionID": AppletAction.openQuickSearch.rawValue])
    rows.append(["type": "button", "title": String(localized: "Applet Settings"), "actionID": AppletAction.openSettings.rawValue])
    let payload: [String: Any] = [
      "version": 1,
      "text": snapshot.isEmpty ? "MaccyXT" : text(for: snapshot),
      "tooltip": String(localized: "Applet Tooltip"),
      "icon": ["symbol": "doc.on.clipboard"],
      "items": rows
    ]
    // Sorted keys keep the bytes stable across identical snapshots, so the
    // publisher can skip unchanged writes and Studio's watcher stays quiet.
    return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
  }

  private func text(for snapshot: Snapshot) -> String {
    let count = snapshot.history.count + snapshot.pinned.count
    return String(format: String(localized: "Applet Item Count"), count)
  }

  private func write(_ data: Data) throws {
    guard let integrations = openIntegrations(create: true) else { throw CocoaError(.fileNoSuchFile) }
    defer { close(integrations) }
    if mkdirat(integrations, "applets", 0o700) != 0, errno != EEXIST { throw CocoaError(.fileWriteNoPermission) }
    guard let applets = IntegrationFileReader.openChildDirectory("applets", of: integrations) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    defer { close(applets) }
    try IntegrationFileWriter.write([data], to: AppletWire.appletID + ".json", relativeTo: applets,
                                    temporaryPrefix: AppletWire.appletID, exclusive: false)
  }

  private func openIntegrations(create: Bool) -> Int32? {
    let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    var directory = open(applicationSupport.path, flags)
    guard directory >= 0 else { return nil }
    for name in [AppletWire.hostDirectoryName, "Integrations"] {
      if create, mkdirat(directory, name, 0o700) != 0, errno != EEXIST {
        close(directory)
        return nil
      }
      guard let child = IntegrationFileReader.openChildDirectory(name, of: directory) else {
        close(directory)
        return nil
      }
      close(directory)
      directory = child
    }
    return directory
  }
}
