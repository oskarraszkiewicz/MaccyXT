import Defaults
import SwiftUI

enum SelectionAppearance {
  case none
  case topConnection
  case bottomConnection
  case topBottomConnection

  func rect(cornerRadius: CGFloat) -> some Shape {
    var cornerRadii = RectangleCornerRadii()
    switch self {
    case .none:
      cornerRadii.topLeading = cornerRadius
      cornerRadii.topTrailing = cornerRadius
      cornerRadii.bottomLeading = cornerRadius
      cornerRadii.bottomTrailing = cornerRadius
    case .topConnection:
      cornerRadii.bottomLeading = cornerRadius
      cornerRadii.bottomTrailing = cornerRadius
    case .bottomConnection:
      cornerRadii.topLeading = cornerRadius
      cornerRadii.topTrailing = cornerRadius
    case .topBottomConnection:
      break
    }
    return .rect(cornerRadii: cornerRadii)
  }
}

struct ListItemView<Title: View, ID: Hashable>: View {
  var id: ID
  var selectionId: UUID
  var appIcon: ApplicationImage?
  var image: NSImage?
  var imageExpected: Bool = false
  var imageIsLoading: Bool = false
  var imageDisplaySize: NSSize? = nil
  var imageBadge: String? = nil
  var accessoryImage: NSImage?
  var attributedTitle: AttributedString?
  var shortcuts: [KeyShortcut]
  var isSelected: Bool
  var selectionIndex: Int?
  var help: LocalizedStringKey?
  var selectionAppearance: SelectionAppearance = .none
  // Complete description used when the row's visual content is hidden from accessibility.
  var accessibilityLabel: String = ""
  var themeRow: IntegrationTheme.Row? = nil
  var themeStack: IntegrationTheme.Stack? = nil
  @ViewBuilder var title: () -> Title

  @Default(.showApplicationIcons) private var showIcons
  @Environment(ModifierFlags.self) private var modifierFlags
  @Environment(\.integrationTheme) private var integrationTheme

  // Use the same selection number for the visible badge and accessibility value.
  private var displaySelectionIndex: String? {
    selectionIndex.map { "\($0 + 1)" }
  }

  private var rowForeground: Color {
    if let text = themeStack?.text { return text.color }
    let explicit = isSelected ? themeRow?.selectedText : themeRow?.text
    return (explicit ?? integrationTheme?.palette?.text)?.color ?? (isSelected ? .white : .primary)
  }

  private var rowBackground: Color {
    // A nearly transparent background preserves macOS 26 hover hit testing.
    guard isSelected else { return .white.opacity(0.001) }
    let selection = themeStack?.selection ?? themeRow?.selection ?? integrationTheme?.palette?.selection
    return selection?.color ?? Color.accentColor.opacity(0.8)
  }

  private var rowContent: some View {
    HStack(spacing: 0) {
      if showIcons, let appIcon {
        VStack {
          Spacer(minLength: 0)
          AppImageView(appImage: appIcon, size: NSSize(width: 15, height: 15))
          Spacer(minLength: 0)
        }
        .padding(.leading, 4)
        .padding(.vertical, 5)
      }

      Spacer()
        .frame(width: themeRow?.horizontalPadding ?? (showIcons ? 5 : 10))

      if let accessoryImage {
        Image(nsImage: accessoryImage)
          .accessibilityIdentifier("copy-history-item")
          .accessibilityHidden(true)
          .padding(.trailing, 5)
          .padding(.vertical, 5)
      }

      if let image {
        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .frame(width: imageDisplaySize?.width ?? image.size.width,
                 height: imageDisplaySize?.height ?? image.size.height)
          .accessibilityIdentifier("copy-history-item")
          .accessibilityHidden(true)
          .padding(.trailing, 5)
          .padding(.vertical, 5)
      } else if imageExpected {
        ZStack {
          RoundedRectangle(cornerRadius: 3)
            .fill(.quaternary)
          Image(systemName: imageIsLoading ? "photo" : "photo.badge.exclamationmark")
            .foregroundStyle(integrationTheme?.palette?.secondaryText?.color ?? .secondary)
        }
        .frame(width: imageDisplaySize?.width ?? HistoryItemDecorator.thumbnailImageSize.width,
               height: imageDisplaySize?.height ?? HistoryItemDecorator.thumbnailImageSize.height)
        .accessibilityHidden(true)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
      } else {
        ListItemTitleView(attributedTitle: attributedTitle, title: title)
          .font(integrationFont(size: themeRow?.fontSize, weight: themeRow?.fontWeight, design: themeRow?.fontDesign))
          .accessibilityHidden(true)
          .padding(.trailing, 5)
      }

      Spacer()

      HStack(spacing: 5) {
        if let imageBadge {
          Text(verbatim: imageBadge)
            .font(.caption.monospaced())
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
        }
        if let displaySelectionIndex {
          Text(displaySelectionIndex)
            .font(.caption)
            .frame(minWidth: 10, alignment: .center)
            .padding(3)
            .background(
              Color.secondary.opacity(isSelected ? 0.5 : 0.8),
              in: Capsule()
            )
            .foregroundStyle(Color.white)
            .accessibilityHidden(true)
        }

        if !shortcuts.isEmpty {
          ZStack(alignment: .trailing) {
            ForEach(shortcuts) { shortcut in
              let visible = shortcut.isVisible(shortcuts, modifierFlags.flags)
              KeyboardShortcutView(shortcut: shortcut)
                .opacity(visible ? 1 : 0)
                .accessibilityHidden(true)
                .frame(width: visible ? nil : 0)
            }
          }
        }
      }
      .padding(.trailing, themeRow?.horizontalPadding ?? 10)
    }
  }

  var body: some View {
    rowContent
      .padding(.vertical, themeRow?.verticalPadding ?? 0)
      .frame(minHeight: themeRow?.minHeight ?? Popup.itemHeight)
      .id(id)
      .frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(rowForeground)
      .background(rowBackground)
      .clipShape(selectionAppearance.rect(cornerRadius: themeRow?.cornerRadius ?? Popup.cornerRadius))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(accessibilityLabel))
      .accessibilityAddTraits(isSelected ? .isSelected : [])
      .accessibilityValue(Text(displaySelectionIndex ?? ""))
      .hoverSelectionId(selectionId)
      .help(help ?? "")
  }
}
