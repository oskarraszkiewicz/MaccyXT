import Defaults
import SwiftUI
import UniformTypeIdentifiers

private struct HistoryViewportKey: EnvironmentKey {
  static let defaultValue: CGRect? = nil
}

extension EnvironmentValues {
  var historyViewport: CGRect? {
    get { self[HistoryViewportKey.self] }
    set { self[HistoryViewportKey.self] = newValue }
  }
}

enum HistoryRowVisibility {
  static func isVisible(frame: CGRect, viewport: CGRect?) -> Bool {
    // Pins live outside the scrolling viewport and use their normal lifetime.
    guard let viewport else { return true }
    return !frame.isEmpty && !viewport.isEmpty && frame.intersects(viewport)
  }
}

struct OpenInApplicationButton: View {
  let application: URL
  let action: () -> Void

  private var icon: NSImage {
    let image = NSWorkspace.shared.icon(forFile: application.path)
    image.size = NSSize(width: 16, height: 16)
    return image
  }

  var body: some View {
    Button(action: action) {
      let name = FileManager.default.displayName(atPath: application.path)
      Label {
        Text(verbatim: name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name)
      } icon: {
        Image(nsImage: icon).renderingMode(.original)
      }
      .labelStyle(.titleAndIcon)
    }
  }
}

struct HistoryItemView: View {
  @Environment(\.integrationTheme) private var theme
  @Bindable var item: HistoryItemDecorator
  var previous: HistoryItemDecorator?
  var next: HistoryItemDecorator?
  var index: Int

  private var selectionAppearance: SelectionAppearance {
    let previousSelected = previous?.isSelected ?? false
    let nextSelected = next?.isSelected ?? false
    switch (previousSelected, nextSelected) {
    case (true, false):
      return .topConnection
    case (false, true):
      return .bottomConnection
    case (true, true):
      return .topBottomConnection
    default:
      return .none
    }
  }

  @Default(.showHexColorSwatch) private var showHexColorSwatch
  @Default(.pasteAsHashAlgorithms) private var pasteAsHashAlgorithms
  @Environment(AppState.self) private var appState
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.historyViewport) private var viewport
  @State private var hasAppeared = false
  @State private var isInViewport = false
  @State private var thumbnailConsumer = UUID()
  @State private var fileIcon: NSImage?
  @State private var fileThumbnail: NSImage?

  private var loadsContent: Bool {
    hasAppeared && isInViewport && scenePhase == .active
  }

  private var colorSwatchImage: NSImage? {
    guard showHexColorSwatch else { return nil }
    return ColorImage.from(item.title)
  }

  private var availablePasteAsFormats: [PasteAsFormat] {
    // Read the setting here so the menu is rebuilt immediately after changing it.
    _ = pasteAsHashAlgorithms
    return Clipboard.shared.availablePasteAsFormats(for: item.item, base64Image: item.isBase64Image)
  }

  private func performSelect() {
    if NSEvent.modifierFlags.contains(.command) && appState.multiSelectionEnabled {
      appState.navigator.addToSelection(item: item)
    } else {
      let flags = NSEvent.ModifierFlags.currentModifierFlags
      Task {
        appState.history.select(item, flags: flags)
      }
    }
  }

  var body: some View {
    ListItemView(
      id: item.id,
      selectionId: item.id,
      appIcon: item.applicationImage,
      image: loadsContent ? item.thumbnailImage : nil,
      imageExpected: item.hasImage,
      imageIsLoading: item.thumbnailImageGenerationTask != nil,
      imageDisplaySize: item.hasImage ? item.thumbnailDisplaySize : nil,
      imageBadge: item.isBase64Image ? "Base64" : nil,
      accessoryImage: loadsContent && item.thumbnailImage == nil ? (fileThumbnail ?? fileIcon ?? colorSwatchImage) : nil,
      attributedTitle: item.attributedTitle,
      shortcuts: item.shortcuts,
      isSelected: item.isSelected,
      selectionIndex: item.multiSelectionIndex,
      selectionAppearance: selectionAppearance,
      accessibilityLabel: item.accessibilityLabel,
      themeRow: theme?.row
    ) {
      Text(verbatim: item.title)
    }
    .accessibilityIdentifier("copy-history-item")
    .buttonAction(performSelect)
    .onDrag {
      MaccyDragSource.provider(for: item.item)
    }
    .onAppear {
      hasAppeared = true
    }
    // LazyVStack can keep rows alive beyond the visible area. Do not let its
    // cached view values keep decoded NSImages after they leave the viewport.
    .onGeometryChange(for: Bool.self) { geometry in
      HistoryRowVisibility.isVisible(frame: geometry.frame(in: .global), viewport: viewport)
    } action: { isInViewport = $0 }
    .onChange(of: loadsContent, initial: true) {
      if loadsContent {
        item.retainThumbnail(for: thumbnailConsumer)
      } else {
        item.releaseThumbnail(for: thumbnailConsumer)
        fileThumbnail = nil
        fileIcon = nil
      }
    }
    .task(id: loadsContent) {
      guard loadsContent else { return }
      guard !item.hasImage else { return }
      // Match image rows: avoid starting QuickLook for transient scroll rows.
      do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      guard !Task.isCancelled else { return }
      let urls = item.item.fileURLs
      guard let url = urls.first else { return }
      if fileIcon == nil {
        // Use the file type icon without opening the file (which may be remote).
        let icon: NSImage?
        if urls.count > 1 {
          icon = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        } else {
          let type = url.hasDirectoryPath ? UTType.folder : (UTType(filenameExtension: url.pathExtension) ?? .data)
          icon = NSWorkspace.shared.icon(for: type).copy() as? NSImage
        }
        icon?.size = NSSize(width: 20, height: 20)
        fileIcon = icon
      }
      let thumbnail = await FileThumbnailLoader.shared.image(
        for: url, size: NSSize(width: 32, height: 32)
      )
      guard !Task.isCancelled else { return }
      fileThumbnail = thumbnail
    }
    .onDisappear {
      hasAppeared = false
      item.releaseThumbnail(for: thumbnailConsumer)
      fileThumbnail = nil
      fileIcon = nil
    }
    .accessibilityAction(named: Text(LocalizedStringKey(item.isPinned ? "Unpin" : "Pin"))) {
      appState.history.togglePin(item)
    }
    .accessibilityAction(named: Text("Delete")) {
      appState.history.delete(item)
    }
    .contextMenu {
      let formats = availablePasteAsFormats
      if item.offersTextActions {
        let transformers = ScriptCommandStore.shared.commands.filter(\.isTextTransformer)
        if !transformers.isEmpty || appState.isTransformingText {
          Menu {
            ForEach(transformers) { command in
              Button(command.displayTitle) {
                appState.transformText(item.item, using: command)
              }
              .disabled(appState.isTransformingText)
            }
            if appState.isTransformingText {
              if !transformers.isEmpty { Divider() }
              Button("Stop Transformation") { appState.cancelTextTransformation() }
            }
          } label: {
            Label("Transform Text", systemImage: "text.badge.checkmark")
          }
        }

        Button {
          appState.history.forceInsert(item)
        } label: {
          Label("Force Insert", systemImage: "keyboard")
        }
        Divider()
      }

      if let document = ClipboardItemActions.OpenDocument(item.item) {
        Menu {
          let applications = document.applications
          ForEach(applications, id: \.self) { application in
            OpenInApplicationButton(application: application) {
              document.open(in: application)
            }
          }
          if !applications.isEmpty { Divider() }
          Button("Other Application…") { document.chooseApplication() }
        } label: {
          Label("Open In", systemImage: "arrow.up.forward.app")
        }
      }

      SaveItemMenu(
        saveAsFile: { ClipboardItemActions.saveAsFile(item.item) },
        saveToDownloads: { ClipboardItemActions.saveToDownloads(item.item) }
      )
      Button("Share", systemImage: "square.and.arrow.up") { ClipboardItemActions.share(item.item) }

      Divider()

      Button {
        ClipboardItemActions.copyOriginal(item.item)
      } label: {
        Label("Copy Original", systemImage: "doc.on.doc")
      }

      if !formats.isEmpty {
        Menu {
          ForEach(formats, id: \.self) { format in
            Button(format.title) {
              appState.history.copyAs(item, format: format)
            }
          }
        } label: {
          Label("Copy As", systemImage: "doc.on.doc.fill")
        }
      }

      if item.isBase64Image {
        Menu {
          ForEach(formats.filter(\.usesImageRepresentation), id: \.self) { format in
            Button(format.title) { appState.history.pasteAs(item, format: format) }
          }
        } label: {
          Label("paste_as_image_menu_title", systemImage: "photo")
        }
        Menu {
          ForEach(formats.filter { !$0.usesImageRepresentation }, id: \.self) { format in
            Button(format.title) { appState.history.pasteAs(item, format: format) }
          }
        } label: {
          Label("paste_as_text_menu_title", systemImage: "textformat")
        }
      } else if !formats.isEmpty {
        Menu {
          ForEach(formats, id: \.self) { format in
            if let shortcutCharacter = format.shortcutCharacter {
              Button(format.title) {
                appState.history.pasteAs(item, format: format)
              }
              .keyboardShortcut(
                KeyEquivalent(shortcutCharacter),
                modifiers: [.command, .option]
              )
            } else {
              Button(format.title) {
                appState.history.pasteAs(item, format: format)
              }
            }
          }
        } label: {
          Text("paste_as_menu_title")
        }
      }
    }
  }
}

struct SaveItemMenu: View {
  let saveAsFile: () -> Void
  let saveToDownloads: () -> Void

  var body: some View {
    Menu {
      Button("Save as a File", systemImage: "square.and.arrow.down", action: saveAsFile)
      Button("Save to Downloads", systemImage: "arrow.down.circle", action: saveToDownloads)
    } label: {
      Label("Save", systemImage: "square.and.arrow.down")
    }
  }
}
