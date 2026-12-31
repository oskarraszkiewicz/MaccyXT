import AppKit
import Foundation
import UniformTypeIdentifiers

enum MaccyDragSource {
  private static let temporaryDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("Maccy", isDirectory: true)
    .appendingPathComponent("Drag", isDirectory: true)

  static func provider(for item: HistoryItem) -> NSItemProvider {
    if let fileURL = item.fileURLs.first {
      return urlProvider(for: fileURL)
    }

    if let imageContent = item.contents.first(where: { content in
      StorageType.images.types.contains(NSPasteboard.PasteboardType(content.type)) && content.hasStoredData
    }), let data = imageContent.data {
      return imageProvider(data: data, type: UTType(imageContent.type) ?? .png)
    }

    return textProvider(
      text: item.previewableText,
      plainTextData: item.text.map { Data($0.utf8) },
      htmlData: item.htmlData,
      rtfData: item.rtfData
    )
  }

  static func provider(for result: QuickSearchResult) -> NSItemProvider {
    switch result.action {
    case .open(let url):
      return urlProvider(for: url)
    case .openColorPicker:
      return textProvider(text: "Color Picker")
    case .pickColorFromScreen:
      return textProvider(text: "Eyedropper")
    case .insertSnippet(let id):
      return textProvider(text: SnippetStore.shared.snippet(id: id)?.content ?? "")
    case .builtIn(let command):
      return textProvider(text: command.title)
    case .script(let id):
      return textProvider(text: ScriptCommandStore.shared.command(id: id)?.displayTitle ?? "")
    case .shortcut(let name):
      return textProvider(text: name)
    case .copy(let value), .search(let value):
      return textProvider(text: value)
    case .applet:
      return NSItemProvider()
    }
  }

  static func urlProvider(
    for url: URL,
    preparation: DragFilePreparation = .shared
  ) -> NSItemProvider {
    // Do not use NSURL's item-provider writer here. A cloud-backed URL must
    // not cause synchronous file/provider access while AppKit starts a drag.
    let provider = NSItemProvider()
    provider.suggestedName = url.lastPathComponent
    let type = url.isFileURL ? UTType.fileURL : .url
    provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
      guard url.isFileURL else {
        completion(Data(url.absoluteString.utf8), nil)
        return nil
      }
      return preparation.load(url: url, completion: completion)
    }
    return provider
  }

  private static func imageProvider(data: Data, type: UTType) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.suggestedName = "Maccy Clipboard.\(type.preferredFilenameExtension ?? "png")"
    registerData(data, as: type, on: provider)
    registerTemporaryFile(data: data, filename: provider.suggestedName ?? "Clipboard.png", on: provider)
    return provider
  }

  private static func textProvider(
    text: String,
    plainTextData: Data? = nil,
    htmlData: Data? = nil,
    rtfData: Data? = nil
  ) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.suggestedName = "Maccy Clipboard.txt"

    if let htmlData {
      registerData(htmlData, as: .html, on: provider)
    }
    if let rtfData {
      registerData(rtfData, as: .rtf, on: provider)
    }

    let plainTextData = plainTextData ?? Data(text.utf8)
    registerData(plainTextData, as: .utf8PlainText, on: provider)
    registerTemporaryFile(data: plainTextData, filename: provider.suggestedName ?? "Clipboard.txt", on: provider)
    return provider
  }

  private static func registerData(_ data: Data, as type: UTType, on provider: NSItemProvider) {
    provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
      completion(data, nil)
      return nil
    }
  }

  private static func registerTemporaryFile(data: Data, filename: String, on provider: NSItemProvider) {
    // Use the pasteboard's URL data instead of registerFileRepresentation.
    // Some macOS/Final Cut combinations incorrectly bridge the latter's
    // callback value from an NSString path to URL and crash the drag source.
    provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
      do {
        try FileManager.default.createDirectory(
          at: temporaryDirectory,
          withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700]
        )
        let fileURL = temporaryDirectory
          .appendingPathComponent(UUID().uuidString)
          .appendingPathComponent(filename)
        try FileManager.default.createDirectory(
          at: fileURL.deletingLastPathComponent(),
          withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: fileURL, options: .atomic)

        // Keep the file available for slow receivers, then remove the private
        // drag copy. The destination has already imported it by that point.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(10 * 60)) {
          try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
        }
        completion(fileURL.dataRepresentation, nil)
      } catch {
        completion(nil, error)
      }
      return nil
    }
  }
}
