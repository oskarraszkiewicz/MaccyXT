import AppKit
import Foundation
import UniformTypeIdentifiers

enum ClipboardItemActions {
  private struct FilePayload {
    var sourceURL: URL?
    var data: Data?
    var filename: String
    var contentType: UTType
  }

  // MARK: - History items

  enum OpenDocument: Sendable {
    case files([URL])
    case clipboard(ImageThumbnailSource, UTType)

    init?(_ item: HistoryItem) {
      let urls = item.fileURLs
      if !urls.isEmpty {
        guard urls.allSatisfy(Self.supportsFile) else { return nil }
        self = .files(urls)
        return
      }

      // Prefer media over accompanying captions, and plain text over HTML from browsers.
      let media = item.contents.first { content in
        guard let type = UTType(content.type) else { return false }
        return Self.isMedia(type) && type.preferredFilenameExtension != nil && content.hasStoredData
      }
      let textTypes: [NSPasteboard.PasteboardType] = [.string, .rtf, .html]
      let text = textTypes.lazy.compactMap { type in
        item.contents.first { $0.type == type.rawValue && $0.hasStoredData }
      }.first
      guard let content = media ?? text, let type = UTType(content.type) else { return nil }
      let documentType: UTType = content.type == NSPasteboard.PasteboardType.string.rawValue ? .plainText : type
      if let data = content.value {
        self = .clipboard(.data(data), documentType)
      } else if let path = content.storagePath {
        self = .clipboard(.file(URL(fileURLWithPath: path)), documentType)
      } else {
        return nil
      }
    }

    private static func isMedia(_ type: UTType) -> Bool {
      type.conforms(to: .image) || type.conforms(to: .audio) ||
        type.conforms(to: .movie) || type.conforms(to: .video)
    }

    private static func supportsFile(_ url: URL) -> Bool {
      guard url.isFileURL else { return false }
      let ext = url.pathExtension.lowercased()
      // Some containers have no registered type until a third-party player is installed.
      if ["mkv", "webm", "avi", "flac", "ogg", "opus", "webp"].contains(ext) { return true }
      guard let type = UTType(filenameExtension: ext) else { return false }
      return type.conforms(to: .text) || isMedia(type)
    }

    @MainActor
    var applications: [URL] {
      let workspace = NSWorkspace.shared
      switch self {
      case .clipboard(_, let type):
        return workspace.urlsForApplications(toOpen: type)
      case .files(let urls):
        guard let first = urls.first else { return [] }
        var apps = workspace.urlsForApplications(toOpen: first)
        for url in urls.dropFirst() where !apps.isEmpty {
          let compatible = Set(workspace.urlsForApplications(toOpen: url))
          apps.removeAll { !compatible.contains($0) }
        }
        return apps
      }
    }

    func prepareURLs() throws -> [URL] {
      switch self {
      case .files(let urls):
        for url in urls { _ = try url.checkResourceIsReachable() }
        return urls
      case .clipboard(let source, let type):
        guard let data = source.read(), let ext = type.preferredFilenameExtension else {
          throw CocoaError(.fileReadUnknown)
        }
        // The receiving app may read lazily. Leave the private copy in macOS temporary storage.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("Maccy Clipboard").appendingPathExtension(ext)
        try data.write(to: url, options: .atomic)
        return [url]
      }
    }

    @MainActor
    func open(in application: URL) {
      AppState.shared.popup.close()
      Task {
        do {
          let urls = try await Task.detached(priority: .userInitiated) { try prepareURLs() }.value
          _ = try await NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: .init())
        } catch {
          NSApp.presentError(error)
        }
      }
    }

    @MainActor
    func chooseApplication() {
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.applicationBundle]
      panel.directoryURL = URL(fileURLWithPath: "/Applications")
      panel.begin { response in
        guard response == .OK, let application = panel.url else { return }
        open(in: application)
      }
    }
  }

  @MainActor
  static func copyOriginal(_ item: HistoryItem) {
    Task { await Clipboard.shared.copy(item) }
  }

  @MainActor
  static func saveAsFile(_ item: HistoryItem) {
    guard let payload = payload(for: item) else { return }
    presentSavePanel(for: payload)
  }

  @MainActor
  static func saveToDownloads(_ item: HistoryItem) {
    guard let payload = payload(for: item) else { return }
    saveToDownloads(payload)
  }

  @MainActor
  static func share(_ item: HistoryItem) {
    if let fileURL = item.fileURLs.first, FileManager.default.fileExists(atPath: fileURL.path) {
      presentSharePicker(items: [fileURL])
    } else if let data = item.imageData, let image = NSImage(data: data) {
      presentSharePicker(items: [image])
    } else if let richText = item.rtf {
      presentSharePicker(items: [richText])
    } else {
      presentSharePicker(items: [item.previewableText])
    }
  }

  // MARK: - Quick Search results

  @MainActor
  static func copyOriginal(_ result: QuickSearchResult) {
    switch result.action {
    case .open(let url):
      Clipboard.shared.copyFileURL(url)
    case .openColorPicker, .pickColorFromScreen:
      return
    case .insertSnippet(let id):
      guard let value = SnippetStore.shared.snippet(id: id)?.content else { return }
      Clipboard.shared.copyInMaccy(value)
    case .builtIn, .script, .shortcut, .applet:
      return
    case .copy(let value), .search(let value):
      Clipboard.shared.copyInMaccy(value)
    }
  }

  @MainActor
  static func copyAs(_ result: QuickSearchResult) {
    if case .applet = result.action { return }
    Clipboard.shared.copyInMaccy(textValue(for: result))
  }

  @MainActor
  static func saveAsFile(_ result: QuickSearchResult) {
    guard let payload = payload(for: result) else { return }
    presentSavePanel(for: payload)
  }

  @MainActor
  static func saveToDownloads(_ result: QuickSearchResult) {
    guard let payload = payload(for: result) else { return }
    saveToDownloads(payload)
  }

  @MainActor
  static func share(_ result: QuickSearchResult) {
    switch result.action {
    case .open(let url):
      presentSharePicker(items: [url])
    case .openColorPicker, .pickColorFromScreen:
      return
    case .insertSnippet(let id):
      guard let value = SnippetStore.shared.snippet(id: id)?.content else { return }
      presentSharePicker(items: [value])
    case .builtIn, .script, .shortcut, .applet:
      return
    case .copy(let value), .search(let value):
      presentSharePicker(items: [value])
    }
  }

  // MARK: - File representations

  private static func payload(for item: HistoryItem) -> FilePayload? {
    if let fileURL = item.fileURLs.first, FileManager.default.fileExists(atPath: fileURL.path) {
      return FilePayload(
        sourceURL: fileURL,
        data: nil,
        filename: fileURL.lastPathComponent,
        contentType: UTType(filenameExtension: fileURL.pathExtension) ?? .data
      )
    }

    if let imageContent = item.contents.first(where: { content in
      StorageType.images.types.contains(NSPasteboard.PasteboardType(content.type)) && content.hasStoredData
    }), let data = imageContent.data {
      let contentType = UTType(imageContent.type) ?? .png
      return FilePayload(
        sourceURL: nil,
        data: data,
        filename: "Maccy Clipboard.\(contentType.preferredFilenameExtension ?? "png")",
        contentType: contentType
      )
    }

    if let data = item.rtfData {
      return FilePayload(sourceURL: nil, data: data, filename: "Maccy Clipboard.rtf", contentType: .rtf)
    }

    if let data = item.htmlData {
      return FilePayload(sourceURL: nil, data: data, filename: "Maccy Clipboard.html", contentType: .html)
    }

    let text = item.text ?? item.previewableText
    guard !text.isEmpty else { return nil }
    return FilePayload(
      sourceURL: nil,
      data: Data(text.utf8),
      filename: "Maccy Clipboard.txt",
      contentType: .utf8PlainText
    )
  }

  private static func payload(for result: QuickSearchResult) -> FilePayload? {
    switch result.action {
    case .open(let url) where FileManager.default.fileExists(atPath: url.path):
      return FilePayload(
        sourceURL: url,
        data: nil,
        filename: url.lastPathComponent,
        contentType: UTType(filenameExtension: url.pathExtension) ?? .data
      )
    case .open, .openColorPicker, .pickColorFromScreen, .insertSnippet, .copy, .search:
      return FilePayload(
        sourceURL: nil,
        data: Data(textValue(for: result).utf8),
        filename: "Quick Search.txt",
        contentType: .utf8PlainText
      )
    case .builtIn, .script, .shortcut, .applet:
      return nil
    }
  }

  static func textValue(for result: QuickSearchResult) -> String {
    switch result.action {
    case .open(let url): return url.isFileURL ? url.path : url.absoluteString
    case .openColorPicker: return "Color Picker"
    case .pickColorFromScreen: return "Eyedropper"
    case .insertSnippet(let id): return SnippetStore.shared.snippet(id: id)?.content ?? ""
    case .builtIn(let command): return command.title
    case .script(let id): return ScriptCommandStore.shared.command(id: id)?.displayTitle ?? ""
    case .shortcut(let name): return name
    case .copy(let value), .search(let value): return value
    case .applet: return ""
    }
  }

  @MainActor
  private static func presentSavePanel(for payload: FilePayload) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = payload.filename
    panel.allowedContentTypes = [payload.contentType]
    panel.canCreateDirectories = true
    panel.begin { response in
      guard response == .OK, let url = panel.url else { return }
      write(payload, to: url)
    }
  }

  @MainActor
  private static func saveToDownloads(_ payload: FilePayload) {
    guard let downloadsURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
      return
    }

    write(payload, to: uniqueURL(in: downloadsURL, filename: payload.filename))
  }

  private static func write(_ payload: FilePayload, to destination: URL) {
    do {
      if let sourceURL = payload.sourceURL {
        guard sourceURL.standardizedFileURL != destination.standardizedFileURL else { return }
        try FileManager.default.copyItem(at: sourceURL, to: destination)
      } else if let data = payload.data {
        try data.write(to: destination, options: .atomic)
      }
    } catch {
      NSApp.presentError(error)
    }
  }

  private static func uniqueURL(in directory: URL, filename: String) -> URL {
    var candidate = directory.appendingPathComponent(filename)
    guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

    let base = candidate.deletingPathExtension().lastPathComponent
    let extensionName = candidate.pathExtension
    var index = 2
    repeat {
      let name = extensionName.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(extensionName)"
      candidate = directory.appendingPathComponent(name)
      index += 1
    } while FileManager.default.fileExists(atPath: candidate.path)
    return candidate
  }

  @MainActor
  private static func presentSharePicker(items: [Any]) {
    AppState.shared.appDelegate?.panel?.presentSharePicker(items: items)
  }
}
