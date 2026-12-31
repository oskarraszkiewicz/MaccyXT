import Foundation
import AppIntents
import ImageIO
import UniformTypeIdentifiers

struct Get: AppIntent, CustomIntentMigratedAppIntent {
  static let intentClassName = "GetIntent"
  // The image no longer goes through a protected file. Require an unlocked
  // device at the action boundary before handing clipboard contents to Shortcuts.
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

  static var title: LocalizedStringResource = "Get Item from Clipboard History"
  static var description = IntentDescription("""
  Gets an item from MaccyXT clipboard history.
  The returned item can be used to access its plain/rich/HTML text, image contents or file location.
  """)

  @Parameter(title: "Selected", default: true)
  var selected: Bool

  @Parameter(title: "Number", default: 1)
  var number: Int

  static var parameterSummary: some ParameterSummary {
    When(\.$selected, .equalTo, false) {
      Summary {
        \.$number
        \.$selected
      }
    } otherwise: {
      Summary {
        \.$selected
      }
    }
  }

  @MainActor
  func perform() async throws -> some IntentResult & ReturnsValue<HistoryItemAppEntity> {
    var item: HistoryItem?
    if selected {
      item = AppState.shared.navigator.selection.first?.item
    } else {
      item = try AppIntentError.item(number: number, in: AppState.shared.history.items).item
    }

    guard let item else {
      throw AppIntentError.notFound
    }

    let intentItem = HistoryItemAppEntity()
    intentItem.text = item.text

    if let html = item.htmlData {
      intentItem.html = String(data: html, encoding: .utf8)
    }

    if let fileURL = item.fileURLs.first {
      intentItem.file = fileURL
    }

    intentItem.image = item.imageData.map(Self.imageFile)

    if let rtf = item.rtfData {
      intentItem.richText = String(data: rtf, encoding: .utf8)
    }

    return .result(value: intentItem)
  }

  static func imageFile(_ data: Data) -> IntentFile {
    let type = CGImageSourceCreateWithData(data as CFData, nil)
      .flatMap { CGImageSourceGetType($0) }
      .flatMap { UTType($0 as String) }
    let filename = "Image-\(UUID().uuidString).\(type?.preferredFilenameExtension ?? "data")"
    return IntentFile(data: data, filename: filename, type: type ?? .data)
  }
}
