import AppKit.NSWorkspace
import Defaults
import Foundation
import Observation
import Sauce

@Observable
class HistoryItemDecorator: Identifiable, Hashable, HasVisibility {
  static func == (lhs: HistoryItemDecorator, rhs: HistoryItemDecorator) -> Bool {
    return lhs.id == rhs.id
  }

  static var previewImageSize: NSSize { NSScreen.forPopup?.visibleFrame.size ?? NSSize(width: 2048, height: 1536) }
  static var thumbnailImageSize: NSSize { NSSize(width: 340, height: Defaults[.imageMaxHeight]) }

  let id = UUID()

  var title: String = ""
  var attributedTitle: AttributedString?

  var isVisible: Bool = true
  var selectionIndex: Int = -1
  var isSelected: Bool {
    return selectionIndex != -1
  }
  var shortcuts: [KeyShortcut] = []

  var application: String? {
    guard Defaults[.showApplicationIcons] else {
      return nil
    }

    if item.universalClipboard {
      return "iCloud"
    }

    guard let bundle = item.application,
      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
    else {
      return nil
    }

    return url.deletingPathExtension().lastPathComponent
  }

  var hasImage: Bool { item.hasImageRepresentation || isBase64Image }
  private(set) var isBase64Image = false
  @ObservationIgnored private var rejectedBase64Image = false

  // Inspect representation metadata only. Detection and all payload reads run
  // on the existing bounded image worker, never during row construction.
  private var previewSource: (source: ImageThumbnailSource, base64: Bool)? {
    if let source = item.imageSource { return (source, false) }
    guard !rejectedBase64Image, let source = item.base64ImageSource else { return nil }
    return (source, true)
  }

  // Menu construction happens while rows render. Advertise by representation
  // metadata only, just like Paste As, and validate bytes when an action runs.
  var offersTextActions: Bool {
    let types = Set(item.contents.compactMap { content -> String? in
      guard content.value != nil || content.storagePath != nil else { return nil }
      return content.type
    })
    let hasText = types.contains(NSPasteboard.PasteboardType.string.rawValue)
      || types.contains(NSPasteboard.PasteboardType.rtf.rawValue)
    let hasFiles = types.contains(NSPasteboard.PasteboardType.fileURL.rawValue)
    return hasText && (!hasFiles || types.contains(NSPasteboard.PasteboardType.universalClipboard.rawValue))
  }

  var previewImageGenerationTask: Task<(), Error>?
  var thumbnailImageGenerationTask: Task<(), Error>?
  var previewImage: NSImage?
  var previewText: String { item.previewableText.displaySafeShortened(to: 2_000) }
  var thumbnailImage: NSImage?
  private(set) var imagePixelSize: NSSize?
  private(set) var imageDisplaySize: NSSize?
  var thumbnailDisplaySize: NSSize {
    let bounds = Self.thumbnailImageSize
    return imageDisplaySize.map { ImagePreviewDimensions.fitting($0, into: bounds) } ?? bounds
  }
  var applicationImage: ApplicationImage? {
    guard Defaults[.showApplicationIcons] else {
      return nil
    }

    return ApplicationImageCache.shared.getImage(item: item)
  }

  var text: String { previewText }

  var isPinned: Bool { item.pin != nil }
  var isUnpinned: Bool { item.pin == nil }

  func hash(into hasher: inout Hasher) {
    // We need to hash title and attributedTitle, so SwiftUI knows it needs to update the view if they chage
    hasher.combine(id)
    hasher.combine(title)
    hasher.combine(attributedTitle)
  }

  private(set) var item: HistoryItem

  private var displayTitle: String {
    let fileURLs = item.fileURLs
    guard !fileURLs.isEmpty else { return item.title }

    return fileURLs.map { url in
      let filename = url.lastPathComponent
      return filename.isEmpty ? url.path : filename
    }.joined(separator: ", ")
  }

  @ObservationIgnored private let imageLoader: ImageThumbnailLoader
  @ObservationIgnored private var thumbnailConsumers: Set<UUID> = []
  
  var multiSelectionIndex: Int? {
    guard AppState.shared.navigator.isMultiSelectInProgress else {
      return nil
    }
    return selectionIndex
  }
  
  // Describe the complete item independently of its potentially truncated visual content.
  var accessibilityLabel: String {
    var parts: [String] = []
    if hasImage, let size = imagePixelSize {
      parts.append(String(format: NSLocalizedString("history_item_image_accessibility_label_no_app", comment: ""), Int(size.width), Int(size.height)))
    } else if hasImage {
      parts.append(NSLocalizedString("history_item_image_accessibility_generic", comment: ""))
    } else {
      parts.append(title)
    }
    if let application = application {
      parts.append(application)
    }
    if isBase64Image { parts.append("Base64") }
    if isPinned {
      parts.append(NSLocalizedString("history_item_pinned_accessibility_value", comment: ""))
    }
    if let index = multiSelectionIndex {
      parts.append(String(format: NSLocalizedString("history_item_selected_accessibility_value", comment: ""), index + 1, AppState.shared.navigator.selection.count))
    }
    return parts.joined(separator: ", ")
  }

  init(
    _ item: HistoryItem,
    shortcuts: [KeyShortcut] = [],
    imageLoader: ImageThumbnailLoader = .shared
  ) {
    self.item = item
    self.imageLoader = imageLoader
    self.shortcuts = shortcuts
    self.title = displayTitle.displaySafeShortened(to: 500)

    synchronizeItemPin()
    synchronizeItemTitle()
  }

  deinit {
    thumbnailImageGenerationTask?.cancel()
    previewImageGenerationTask?.cancel()
  }

  @MainActor
  func ensureThumbnailImage(afterSettling: Bool = false) {
    guard thumbnailImage == nil, thumbnailImageGenerationTask == nil,
          let source = previewSource else { return }
    thumbnailImageGenerationTask = imageTask(source: source.source, preview: false,
                                             base64: source.base64, afterSettling: afterSettling)
  }

  @MainActor
  func ensurePreviewImage() {
    guard previewImage == nil, previewImageGenerationTask == nil,
          let source = previewSource else { return }
    previewImageGenerationTask = imageTask(source: source.source, preview: true, base64: source.base64)
  }

  @MainActor
  private func imageTask(source: ImageThumbnailSource, preview: Bool, base64: Bool,
                         afterSettling: Bool = false) -> Task<(), Error> {
    let size = preview ? Self.previewImageSize : Self.thumbnailImageSize
    let loader = imageLoader
    return Task { @MainActor [weak self] in
      // Fast scrolling often shows a row for only a frame or two. Cancel during
      // this window before entering an ImageIO decode that cannot be interrupted.
      if afterSettling { try await Task.sleep(for: .milliseconds(80)) }
      guard !Task.isCancelled else { return }
      let thumbnail = await loader.thumbnail(from: source, fitting: size, base64Encoded: base64)
      // Do not retain the decorator while waiting, or let an older cancelled
      // request overwrite a replacement request's image/task handle.
      guard !Task.isCancelled, let self else { return }
      if base64 {
        if thumbnail?.image != nil {
          self.isBase64Image = true
        } else {
          self.rejectedBase64Image = true
        }
      }
      // Keep only these small values when the bitmap leaves the viewport.
      if let pixelSize = thumbnail?.pixelSize { self.imagePixelSize = pixelSize }
      if let displaySize = thumbnail?.displaySize { self.imageDisplaySize = displaySize }
      if preview {
        self.previewImage = thumbnail?.image
        self.previewImageGenerationTask = nil
      } else {
        self.thumbnailImage = thumbnail?.image
        self.thumbnailImageGenerationTask = nil
      }
    }
  }

  @MainActor
  func retainThumbnail(for consumer: UUID) {
    thumbnailConsumers.insert(consumer)
    ensureThumbnailImage(afterSettling: true)
  }

  @MainActor
  func releaseThumbnail(for consumer: UUID) {
    thumbnailConsumers.remove(consumer)
    if thumbnailConsumers.isEmpty {
      cleanupThumbnailImage()
    }
  }

  @MainActor
  func asyncGetPreviewImage() async -> NSImage? {
    guard !Task.isCancelled else { return nil }
    if let image = previewImage {
      return image
    }
    ensurePreviewImage()
    _ = await previewImageGenerationTask?.result
    return Task.isCancelled ? nil : previewImage
  }

  @MainActor
  func cleanupImages() {
    cleanupThumbnailImage()
    cleanupPreviewImage()
  }

  @MainActor
  private func cleanupThumbnailImage() {
    thumbnailImageGenerationTask?.cancel()
    thumbnailImageGenerationTask = nil
    thumbnailImage = nil
  }

  @MainActor
  func cleanupPreviewImage() {
    previewImageGenerationTask?.cancel()
    previewImageGenerationTask = nil
    previewImage = nil
  }

  @MainActor
  func sizeImages() async {
    ensurePreviewImage()
    ensureThumbnailImage()
    _ = await previewImageGenerationTask?.result
    _ = await thumbnailImageGenerationTask?.result
  }

  func highlight(_ query: String, _ ranges: [Range<String.Index>]) {
    guard !query.isEmpty, !title.isEmpty else {
      attributedTitle = nil
      return
    }

    var attributedString = AttributedString(title.displaySafeShortened(to: 500))
    for range in ranges {
      if let lowerBound = AttributedString.Index(range.lowerBound, within: attributedString),
         let upperBound = AttributedString.Index(range.upperBound, within: attributedString) {
        switch Defaults[.highlightMatch] {
        case .bold:
          attributedString[lowerBound..<upperBound].font = .bold(.body)()
        case .italic:
          attributedString[lowerBound..<upperBound].font = .italic(.body)()
        case .underline:
          attributedString[lowerBound..<upperBound].underlineStyle = .single
        default:
          attributedString[lowerBound..<upperBound].backgroundColor = .findHighlightColor
          attributedString[lowerBound..<upperBound].foregroundColor = .black
        }
      }
    }

    attributedTitle = attributedString
  }

  @MainActor
  func togglePin() {
    if item.pin != nil {
      item.pin = nil
    } else {
      let pin = HistoryItem.randomAvailablePin
      item.pin = pin
    }
  }

  private func synchronizeItemPin() {
    _ = withObservationTracking {
      item.pin
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        if let pin = self.item.pin {
          self.shortcuts = KeyShortcut.create(character: pin)
        }
        self.synchronizeItemPin()
      }
    }
  }

  private func synchronizeItemTitle() {
    _ = withObservationTracking {
      displayTitle
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.title = self.displayTitle.displaySafeShortened(to: 500)
        self.synchronizeItemTitle()
      }
    }
  }
}
