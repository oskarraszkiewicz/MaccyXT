import AppKit
import Defaults
import KeyboardShortcuts
import SwiftUI

struct PreviewItemView: View {
  static var largeTextThreshold = 1_000

  var item: HistoryItemDecorator
  @Default(.showApplicationIcons) private var showApplicationIcons
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.integrationTheme) private var integrationTheme
  @State private var loadedText: String?
  @State private var loadedImage: NSImage?
  @State private var finishedLoading = false
  @State private var loadGeneration = UUID()

  private var previewAspectRatio: CGFloat {
    let size = item.imageDisplaySize ?? item.imagePixelSize ?? HistoryItemDecorator.previewImageSize
    guard size.width > 0, size.height > 0 else { return 1 }
    return size.width / size.height
  }

  @ViewBuilder
  func previewImage(@ViewBuilder content: () -> some View) -> some View {
    content()
      .aspectRatio(contentMode: .fit)
      .clipShape(.rect(cornerRadius: 5))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if item.hasImage {
        previewImage {
          if let image = loadedImage {
            Image(nsImage: image).resizable()
          } else {
            ZStack {
              Color.gray.opacity(0.3)
              if finishedLoading {
                Image(systemName: "photo.badge.exclamationmark")
                  .symbolRenderingMode(.multicolor)
              } else {
                ProgressView()
              }
            }
            .aspectRatio(previewAspectRatio, contentMode: .fit)
          }
        }
      } else if let text = loadedText {
        if text.utf16.count >= Self.largeTextThreshold {
          LargeTextPreviewView(text: text, textColor: integrationTheme?.previewText, style: integrationTheme?.preview)
            .id("textpreview-\(item.id)")
        } else {
          ScrollView {
            Text(text)
              .font(previewFont)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxWidth: .infinity)
        }
      } else {
        ProgressView().frame(maxWidth: .infinity)
      }

      Spacer(minLength: 0)

      Divider()
        .padding(.bottom)

      if item.isBase64Image {
        Text(verbatim: "Base64")
          .font(.caption.monospaced())
      }

      if showApplicationIcons,
         let application = item.application,
         let applicationImage = item.applicationImage {
        HStack(spacing: 3) {
          Text("Application", tableName: "PreviewItemView")
          AppImageView(
            appImage: applicationImage,
            size: NSSize(width: 11, height: 11)
          )
          Text(application)
        }
      }

      if item.hasImage, let size = item.imagePixelSize {
        HStack(spacing: 3) {
          Text("Dimensions", tableName: "PreviewItemView")
          Text("\(Int(size.width))×\(Int(size.height))")
        }
      }

      HStack(spacing: 3) {
        Text("FirstCopyTime", tableName: "PreviewItemView")
        Text(item.item.firstCopiedAt, style: .date)
        Text(item.item.firstCopiedAt, style: .time)
      }

      HStack(spacing: 3) {
        Text("LastCopyTime", tableName: "PreviewItemView")
        Text(item.item.lastCopiedAt, style: .date)
        Text(item.item.lastCopiedAt, style: .time)
      }

      HStack(spacing: 3) {
        Text("NumberOfCopies", tableName: "PreviewItemView")
        Text(String(item.item.numberOfCopies))
      }
    }
    .foregroundColor(integrationTheme?.previewText?.color)
    .background {
      if let background = integrationTheme?.preview?.background?.color {
        background
      }
    }
    .controlSize(.small)
    .task(id: "\(item.id)-\(scenePhase)") {
      clearPreview()
      guard scenePhase == .active else { return }
      // Navigation may change selection repeatedly before the next frame.
      // Do not decode each intermediate full preview along the way.
      do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      guard !Task.isCancelled else { return }
      let generation = loadGeneration
      let image = await item.asyncGetPreviewImage()
      if item.hasImage {
        guard !Task.isCancelled, generation == loadGeneration, scenePhase == .active else { return }
        loadedImage = image
      } else {
        let snapshot = item.item.textPreviewSnapshot
        let text = await HistoryTextPreviewLoader.shared.text(from: snapshot)
        guard !Task.isCancelled, generation == loadGeneration, scenePhase == .active else { return }
        loadedText = text
      }
      finishedLoading = true
    }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { clearPreview() }
    }
    .onDisappear {
      clearPreview()
    }
  }

  private func clearPreview() {
    loadGeneration = UUID()
    loadedText = nil
    loadedImage = nil
    finishedLoading = false
    item.cleanupPreviewImage()
  }

  private var previewFont: Font {
    let style = integrationTheme?.preview
    return integrationFont(size: style?.fontSize, weight: style?.fontWeight, design: style?.fontDesign) ?? .body
  }
}

struct LargeTextPreviewView: NSViewRepresentable {
  let text: String
  var textColor: IntegrationTheme.RGB?
  var style: IntegrationTheme.Preview? = nil

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = Self.makeScrollView(text: text)
    updateContent(in: scrollView)
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    updateContent(in: scrollView)
  }

  func updateContent(in scrollView: NSScrollView) {
    guard let textView = scrollView.documentView as? NSTextView else { return }
    if textView.string != text { textView.string = text }
    let color = textColor.map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1) }
      ?? .labelColor
    if textView.textColor != color { textView.textColor = color }
    let font = previewFont
    if textView.font != font { textView.font = font }
  }

  private var previewFont: NSFont {
    let size = style?.fontSize.map { CGFloat($0) } ?? NSFont.systemFontSize
    let weight: NSFont.Weight = switch style?.fontWeight {
    case .medium: .medium
    case .semibold: .semibold
    case .bold: .bold
    case .regular, nil: .regular
    }
    if style?.fontDesign == .monospaced { return .monospacedSystemFont(ofSize: size, weight: weight) }
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    let design: NSFontDescriptor.SystemDesign
    switch style?.fontDesign {
    case .rounded: design = .rounded
    case .serif: design = .serif
    default: return base
    }
    return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? base
  }

  static func makeScrollView(text: String) -> NSScrollView {
    let textView = NSTextView(usingTextLayoutManager: true)
    textView.isEditable = false
    textView.isSelectable = false
    textView.isRichText = false
    textView.drawsBackground = false
    textView.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    textView.textColor = .labelColor
    textView.textContainerInset = .zero
    textView.minSize = .zero
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.lineFragmentPadding = 0
    textView.textContainer?.widthTracksTextView = true
    textView.textContainer?.heightTracksTextView = false
    textView.string = text

    let scrollView = NSScrollView()
    scrollView.documentView = textView
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.drawsBackground = false
    return scrollView
  }
}
