import Darwin
import Foundation

/// Data supplied by a local producer. No process, script, or URL template is evaluated.
struct AppletDocument: Equatable, Sendable {
  static let maximumBytes = 256 * 1024
  static let maximumSources = 12
  static let maximumEntries = 256
  static let menuPrefix = "applet:"

  enum Action: Equatable, Sendable {
    case copy(String), open(URL), emit(String)
  }

  struct Entry: Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let icon: IntegrationIcon?
    let action: Action
    fileprivate let index: String
  }

  struct Match: Equatable, Sendable {
    let sourceID: String
    let entry: Entry
  }

  let text: String
  let tooltip: String?
  let percentage: Double?
  let icon: IntegrationIcon?
  let classes: [String]
  let items: [MenuSourceDocument.Row]
  let search: [Entry]

  var menuItems: [MenuSourceDocument.Row] {
    items.contains { $0 != .separator } ? items : [.label(text, icon: icon)]
  }

  static func normalizedIDs(_ ids: [String]) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for id in ids where IntegrationValues.isValidID(id) && seen.insert(id).inserted {
      result.append(id)
      if result.count == maximumSources { break }
    }
    return result
  }

  /// Keep the namespace in responses so two producers with the same basename cannot be confused.
  static func menuID(_ reference: String) -> String? {
    guard reference.hasPrefix(menuPrefix) else { return nil }
    let id = String(reference.dropFirst(menuPrefix.count))
    return IntegrationValues.isValidID(id) ? id : nil
  }

  private struct Wire: Decodable {
    let version: Int
    let text: String
    let tooltip: String?
    let percentage: Double?
    let icon: IntegrationIcon?
    let classes: [String]?
    let items: [MenuSourceDocument.WireRow]?
    let search: [WireEntry]?
  }

  private struct WireEntry: Decodable {
    let id: String
    let title: String
    let subtitle: String?
    let keywords: [String]?
    let icon: IntegrationIcon?
    let copy: String?
    let url: String?
    let actionID: String?

    var action: Action? {
      switch (copy, url, actionID) {
      case (let value?, nil, nil) where (1...8192).contains(value.utf8.count) && !value.utf8.contains(0):
        return .copy(value)
      case (nil, let url?, nil): return IntegrationValues.validWebURL(url).map(Action.open)
      case (nil, nil, let id?) where IntegrationValues.isValidID(id): return .emit(id)
      default: return nil
      }
    }
  }

  private static func validTitle(_ value: String) -> Bool {
    (1...120).contains(value.utf8.count) && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
  }

  fileprivate static func fold(_ value: String) -> String {
    value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                  locale: Locale(identifier: "en_US_POSIX")).replacingOccurrences(of: "ł", with: "l")
  }

  static func decode(_ data: Data) -> Self? {
    guard data.count <= maximumBytes, !data.contains(0), String(data: data, encoding: .utf8) != nil,
          let value = try? JSONDecoder().decode(Wire.self, from: data), value.version == 1,
          validTitle(value.text), value.tooltip.map({ $0.utf8.count <= 1024 && !$0.utf8.contains(0) }) ?? true,
          value.percentage.map({ (0...100).contains($0) }) ?? true,
          let items = MenuSourceDocument.validated(value.items ?? [], isValidTitle: validTitle,
                                                   webURL: IntegrationValues.validWebURL),
          (value.search?.count ?? 0) <= maximumEntries else { return nil }
    let classes = value.classes ?? []
    guard classes.count <= 8, classes.allSatisfy({ name in
      (1...32).contains(name.utf8.count) && name.utf8.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
      }
    }) else { return nil }
    var forms = Set<String>()
    for case .form(let form, _) in items where !forms.insert(form.id).inserted { return nil }
    var ids = Set<String>()
    var entries: [Entry] = []
    for row in value.search ?? [] {
      let keywords = row.keywords ?? []
      guard IntegrationValues.isValidID(row.id), ids.insert(row.id).inserted, validTitle(row.title),
            row.subtitle.map(validTitle) ?? true, keywords.count <= 16, keywords.allSatisfy(validTitle),
            let action = row.action else { return nil }
      let index = fold(([row.title, row.subtitle ?? ""] + keywords).joined(separator: " "))
      entries.append(Entry(id: row.id, title: row.title, subtitle: row.subtitle,
                           icon: row.icon ?? value.icon, action: action, index: index))
    }
    return Self(text: value.text, tooltip: value.tooltip, percentage: value.percentage,
                icon: value.icon, classes: classes, items: items, search: entries)
  }

  /// Read a snapshot from an already opened integrations directory.
  static func read(_ id: String, from integrations: Int32) -> Self? {
    guard IntegrationValues.isValidID(id),
          let directory = IntegrationFileReader.openChildDirectory("applets", of: integrations) else { return nil }
    defer { close(directory) }
    return IntegrationFileReader.readFile(id + ".json", from: directory, limit: maximumBytes, singleLink: true)
      .flatMap(decode)
  }
}

/// One cache per host. A query only checks configured files and never reaches the producer.
actor AppletRepository {
  // Identity and timestamps are taken from the open file, not a path checked before open.
  private struct Stamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modified: Int
    let modifiedNS: Int
    let changed: Int
    let changedNS: Int

    init?(_ file: Int32) {
      var info = stat()
      guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
            (0...off_t(AppletDocument.maximumBytes)).contains(info.st_size) else { return nil }
      device = info.st_dev
      inode = info.st_ino
      size = info.st_size
      modified = info.st_mtimespec.tv_sec
      modifiedNS = info.st_mtimespec.tv_nsec
      changed = info.st_ctimespec.tv_sec
      changedNS = info.st_ctimespec.tv_nsec
    }
  }

  private let appDirectoryName: String
  private let applicationSupport: URL?
  private var cache: [String: (Stamp, AppletDocument?)] = [:]

  init(appDirectoryName: String, applicationSupport: URL? = FileManager.default.urls(
    for: .applicationSupportDirectory, in: .userDomainMask
  ).first) {
    self.appDirectoryName = appDirectoryName
    self.applicationSupport = applicationSupport
  }

  func openDirectory() -> Int32? {
    guard ["MaccyXT", "MenuBar Studio"].contains(appDirectoryName),
          let applicationSupport, applicationSupport.isFileURL,
          let integration = IntegrationFileReader.openIntegrations(in: applicationSupport,
            appDirectoryName: appDirectoryName, strictRoot: true) else { return nil }
    defer { close(integration) }
    return IntegrationFileReader.openChildDirectory("applets", of: integration)
  }

  private func snapshots(ids: Set<String>) -> [String: AppletDocument] {
    guard !ids.isEmpty, let directory = openDirectory() else { cache.removeAll(); return [:] }
    defer { close(directory) }
    cache = cache.filter { ids.contains($0.key) }
    var result: [String: AppletDocument] = [:]
    for id in ids where IntegrationValues.isValidID(id) {
      if Task.isCancelled { break }
      guard let file = IntegrationFileReader.openFile(id + ".json", in: directory) else {
        cache[id] = nil
        continue
      }
      defer { close(file) }
      guard let stamp = Stamp(file) else { cache[id] = nil; continue }
      if let cached = cache[id], cached.0 == stamp {
        result[id] = cached.1
        continue
      }
      guard let data = try? IntegrationFileReader.readRegularFile(file, limit: AppletDocument.maximumBytes,
        singleLink: true, checkCancellation: { try Task.checkCancellation() }), Stamp(file) == stamp else { continue }
      let document = AppletDocument.decode(data)
      cache[id] = (stamp, document)
      result[id] = document
    }
    return result
  }

  func search(ids: [String], query: String, limit: Int = 12) -> [AppletDocument.Match] {
    guard limit > 0, query.utf8.count <= 512, !Task.isCancelled else { return [] }
    let tokens = AppletDocument.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    guard !tokens.isEmpty else { return [] }
    let ids = AppletDocument.normalizedIDs(ids)
    let documents = snapshots(ids: Set(ids))
    var matches: [AppletDocument.Match] = []
    for id in ids {
      guard let doc = documents[id] else { continue }
      for entry in doc.search {
        if Task.isCancelled { return [] }
        if tokens.allSatisfy({ entry.index.contains($0) }) {
          matches.append(.init(sourceID: id, entry: entry))
          if matches.count == min(limit, 40) { return matches }
        }
      }
    }
    return matches
  }
}

/// A click is a message, never a command. No search terms or clipboard data are included.
struct AppletEvent: Encodable, Sendable {
  let version = 1
  let id = UUID().uuidString.lowercased()
  let submittedAt = Date()
  let sourceID: String
  let actionID: String

  static func send(sourceID: String, actionID: String, appDirectoryName: String,
                   applicationSupport: URL? = FileManager.default.urls(
                     for: .applicationSupportDirectory, in: .userDomainMask
                   ).first) async -> Bool {
    guard AppletDocument.menuID(sourceID) != nil, IntegrationValues.isValidID(actionID) else { return false }
    let event = Self(sourceID: sourceID, actionID: actionID)
    return await Task.detached(priority: .userInitiated) {
      do {
        try event.publish(applicationDirectoryName: appDirectoryName, applicationSupport: applicationSupport)
        return true
      } catch {
        return false
      }
    }.value
  }

  private enum Failure: Error { case invalidSubmission, unavailable }

  private func publish(applicationDirectoryName: String, applicationSupport: URL?) throws {
    guard UUID(uuidString: id) != nil, ["MaccyXT", "MenuBar Studio"].contains(applicationDirectoryName)
    else { throw Failure.invalidSubmission }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(self)
    guard let applicationSupport, applicationSupport.isFileURL,
          let integration = IntegrationFileReader.openIntegrations(in: applicationSupport,
                                                                  appDirectoryName: applicationDirectoryName,
                                                                  strictRoot: true) else {
      throw Failure.unavailable
    }
    defer { close(integration) }
    if mkdirat(integration, "outbox", 0o700) != 0 && errno != EEXIST { throw Failure.unavailable }
    guard let outbox = IntegrationFileReader.openChildDirectory("outbox", of: integration) else {
      throw Failure.unavailable
    }
    defer { close(outbox) }
    var info = stat()
    guard fstat(outbox, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
    else { throw Failure.unavailable }
    do {
      try IntegrationFileWriter.write([data], to: id + ".json", relativeTo: outbox,
                                      temporaryPrefix: id, exclusive: true, syncToDisk: true)
    } catch {
      throw Failure.unavailable
    }
  }
}
