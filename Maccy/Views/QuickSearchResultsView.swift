import SwiftUI

struct QuickSearchResultsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.integrationTheme) private var theme
  @Environment(\.integrationIconPixels) private var pixels

  var body: some View {
    let grouped = Dictionary(grouping: appState.quickSearch.results, by: \.category)
    let quickMode = appState.quickSearchOnlyMode

    VStack(alignment: .leading, spacing: 4) {
      ForEach([QuickResultCategory.recent, .command, .script, .shortcut, .snippet, .website, .colorPicker, .calculation, .character, .application, .file, .applet], id: \.self) { category in
        if let results = grouped[category], !results.isEmpty {
          if !quickMode {
            Text(category.title)
              .font(.caption.weight(.semibold))
              .foregroundStyle(theme?.palette?.secondaryText?.color ?? .secondary)
              .padding(.horizontal, Popup.horizontalPadding)
              .padding(.top, 8)
          }

          ForEach(results) { result in
            resultRow(result, category: category, quickMode: quickMode)
          }
        }
      }
    }
    .padding(.horizontal, quickMode ? (theme?.panel?.horizontalPadding ?? Popup.quickSearchInset) : 0)
  }

  @ViewBuilder private func resultRow(
    _ result: QuickSearchResult,
    category: QuickResultCategory,
    quickMode: Bool
  ) -> some View {
    let row = theme?.row
    let selected = appState.quickSearch.selectedResult?.id == result.id
    let iconStyle = result.isApplication ? theme?.icons?.application : nil
    let iconSize = iconStyle?.size.map { CGFloat($0) } ?? (category == .file ? 32 : (quickMode ? 26 : 22))
    let bundleID = iconStyle?.overrides != nil
      ? result.url.flatMap { Bundle(url: $0)?.bundleIdentifier }
      : nil
    let replacement = iconStyle.flatMap {
      IntegrationIconPresentation.replacement(for: $0, bundleIdentifier: bundleID, size: iconSize, pixels: pixels)
    }
    let button = Button {
      appState.quickSearch.select(result, recording: appState.history.searchQuery)
    } label: {
      HStack(spacing: quickMode ? Popup.quickSearchRowSpacing : 10) {
        QuickSearchResultIcon(
          url: category == .file ? result.url : nil,
          fallback: replacement ?? result.icon,
          systemImage: category.systemImage,
          isSymbol: category != .application && category != .file && category != .applet,
          size: iconSize,
          style: iconStyle
        )
        .foregroundStyle(theme?.rowText(selected: selected)?.color ?? .primary)
        .frame(width: quickMode ? max(Popup.quickSearchIconColumn, iconSize) : nil)

        VStack(alignment: .leading, spacing: quickMode ? 3 : 1) {
          Text(result.title)
            .font(integrationFont(size: row?.fontSize, weight: row?.fontWeight, design: row?.fontDesign,
                                  defaultWeight: quickMode ? .medium : .regular, defaultSize: quickMode ? 14 : nil)
                  ?? (quickMode ? .system(size: 14, weight: .medium) : .body))
            .foregroundStyle(theme?.rowText(selected: selected)?.color ?? .primary)
            .lineLimit(1)
          if !result.subtitle.isEmpty && result.subtitle != result.title {
            Text(result.subtitle)
              .font(quickMode ? .system(size: 10) : .caption)
              .foregroundStyle(theme?.palette?.secondaryText?.color ?? .secondary)
              .lineLimit(1)
          }
        }

        Spacer(minLength: 0)

        if quickMode {
          Text("↵")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(theme?.palette?.accent?.color ?? .secondary)
            .opacity(selected ? 1 : 0)
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, row?.horizontalPadding ?? (quickMode ? Popup.quickSearchRowInset : Popup.horizontalPadding))
      .padding(.vertical, row?.verticalPadding ?? 5)
      .frame(minHeight: row?.minHeight.map { CGFloat($0) } ?? (quickMode ? 38 : nil))
      .contentShape(Rectangle())
      .background {
        if selected {
          RoundedRectangle(cornerRadius: row?.cornerRadius ?? (quickMode ? 9 : 6))
            .fill(theme?.rowSelection?.color ?? Color.white.opacity(0.18))
        }
      }
    }
    .buttonStyle(.plain)
    .id(result.id)
    .accessibilityLabel(Text(result.title))
    .popover(isPresented: Binding(
      get: { appState.quickSearch.contextMenuResult?.id == result.id },
      set: { presented in
        if !presented && appState.quickSearch.contextMenuResult?.id == result.id {
          appState.quickSearch.contextMenuResult = nil
        }
      }
    ), arrowEdge: .trailing) {
      QuickSearchActionsView(result: result)
    }
    .contextMenu {
      QuickSearchActionsView(result: result)
    }

    if category == .applet {
      button.accessibilityValue(Text(verbatim: result.subtitle))
    } else {
      button.onDrag { MaccyDragSource.provider(for: result) }
    }
  }
}

private struct QuickSearchResultIcon: View {
  let url: URL?
  let fallback: NSImage?
  let systemImage: String
  let isSymbol: Bool
  let size: CGFloat
  let style: IntegrationTheme.Icons.Style?
  @State private var thumbnail: NSImage?

  var body: some View {
    Group {
      if let image = thumbnail ?? fallback {
        let template = style.map { IntegrationIconPresentation.usesTemplate(image, style: $0) }
          ?? (isSymbol || image.isTemplate)
        Image(nsImage: image)
          .renderingMode(template ? .template : .original)
          .resizable()
          .aspectRatio(contentMode: .fit)
      } else {
        Image(systemName: systemImage)
          .font(.system(size: 16))
      }
    }
    .integrationIconTint(style?.tint)
    .frame(width: size, height: size)
    .accessibilityHidden(true)
    .task(id: url) {
      thumbnail = nil
      guard let url, url.isFileURL else { return }
      let image = await FileThumbnailLoader.shared.image(
        for: url, size: NSSize(width: size, height: size)
      )
      guard !Task.isCancelled else { return }
      thumbnail = image
    }
    .onDisappear { thumbnail = nil }
  }
}

private struct QuickSearchActionsView: View {
  let result: QuickSearchResult
  @State private var characterVariants: [UnicodeCharacter] = []

  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  private var isPinned: Bool {
    appState.quickSearch.isPinned(result)
  }

  private var isIgnored: Bool {
    guard let identifier = result.configurationIdentifier else { return false }
    return QuickSearchConfigurationStore.shared.configuration(for: identifier).isIgnored
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        dismiss()
        appState.quickSearch.select(result)
      } label: {
        Label(result.actionTitle, systemImage: result.actionIcon)
      }

      if result.supportsContentActions {
        SaveItemMenu(
          saveAsFile: {
            dismiss()
            ClipboardItemActions.saveAsFile(result)
          },
          saveToDownloads: {
            dismiss()
            ClipboardItemActions.saveToDownloads(result)
          }
        )
        Button("Share", systemImage: "square.and.arrow.up") {
          dismiss()
          ClipboardItemActions.share(result)
        }

        if offersCopyOriginal {
          Divider()
          Button("Copy Original", systemImage: "doc.on.doc") {
            dismiss()
            ClipboardItemActions.copyOriginal(result)
          }
        }

        if result.url != nil {
          Menu {
            Button("Plain Text") {
              dismiss()
              ClipboardItemActions.copyAs(result)
            }
          } label: {
            Label("Copy As", systemImage: "doc.on.doc.fill")
          }
        }
      }

      if result.isApplication {
        Button {
          dismiss()
          result.openNewInstance()
        } label: {
          Label("Open New Instance", systemImage: "plus.square")
        }
      }

      if result.configurationIdentifier != nil {
        Divider()

        Button {
          dismiss()
          appState.quickSearch.togglePin(for: result)
        } label: {
          Label(
            isPinned ? "Unpin" : "Pin",
            systemImage: isPinned ? "pin.slash" : "pin"
          )
        }

        Button {
          dismiss()
          appState.openQuickSearchConfiguration(for: result)
        } label: {
          Label("Properties…", systemImage: "slider.horizontal.3")
        }

        Button {
          dismiss()
          appState.quickSearch.setIgnored(!isIgnored, for: result)
        } label: {
          Label(isIgnored ? "Stop Ignoring" : "Ignore", systemImage: isIgnored ? "eye" : "eye.slash")
        }

        if result.isRemovable {
          Divider()
          Button(role: .destructive) {
            dismiss()
            appState.quickSearch.remove(result)
          } label: {
            Label("Remove", systemImage: "trash")
          }
        }
      }

      if let character = result.character {
        Divider()
        if !characterVariants.isEmpty {
          Menu("Variants") {
            ForEach(characterVariants) { variant in
              Button("\(variant.value)  \(variant.name)") {
                UnicodeCatalog.shared.record(variant)
                Clipboard.shared.copyInMaccy(variant.value)
                AppState.shared.popup.close()
              }
            }
          }
        }
        Button(
          UnicodeCatalog.shared.isFavorite(character) ? "Remove from Favorites" : "Add to Favorites",
          systemImage: UnicodeCatalog.shared.isFavorite(character) ? "star.slash" : "star"
        ) {
          UnicodeCatalog.shared.toggleFavorite(character)
        }
      }
    }
    .padding(6)
    .fixedSize()
    .task(id: result.character?.id) {
      guard let character = result.character else { return }
      characterVariants = await UnicodeCatalog.shared.variants(of: character)
    }
  }

  private var offersCopyOriginal: Bool {
    // The primary Copy action can apply a skin tone to a character.
    if case .copy = result.action { return result.character != nil }
    return true
  }
}

private extension QuickResultCategory {
  var title: LocalizedStringKey {
    switch self {
    case .recent: "quick_results_recent"
    case .snippet: "Snippets"
    case .website: "Websites"
    case .command: "Commands"
    case .script: "Script Commands"
    case .shortcut: "Shortcuts"
    case .colorPicker: "Color Picker"
    case .calculation: "quick_results_calculations"
    case .character: "Characters"
    case .application: "quick_results_applications"
    case .file: "quick_results_files"
    case .applet: "Quick Search Applet Sources"
    }
  }

  var systemImage: String {
    switch self {
    case .recent: "clock.arrow.circlepath"
    case .snippet: "text.quote"
    case .website: "link"
    case .command: "command"
    case .script: "terminal"
    case .shortcut: "square.stack.3d.up"
    case .colorPicker: "paintpalette"
    case .calculation: "function"
    case .character: "character.cursor.ibeam"
    case .application: "app"
    case .file: "doc"
    case .applet: "square.stack"
    }
  }
}
