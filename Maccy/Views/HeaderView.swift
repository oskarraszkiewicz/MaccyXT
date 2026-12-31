import Defaults
import SwiftUI

struct HeaderView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.integrationTheme) private var theme

  let controller: SlideoutController
  @FocusState.Binding var searchFocused: Bool

  var previewPlacement: SlideoutPlacement {
    return controller.placement
  }

  var body: some View {
    @Bindable var appState = appState

    Group {
      if appState.quickSearchOnlyMode {
        QuickSearchHeaderView(
          searchFocused: $searchFocused,
          query: $appState.history.searchQuery
        )
      } else {
        HStack(spacing: 6) {
          ListHeaderView(
            searchFocused: $searchFocused,
            searchQuery: $appState.history.searchQuery
          )

          ToolbarButton {
            controller.togglePreview()
          } label: {
            Image(
              systemName: previewPlacement == .right
                ? "sidebar.left" : "sidebar.right"
            )
          }
          .shortcutKeyHelp(
            name: .togglePreview,
            key: controller.state.isOpen ? "ClosePreview" : "OpenPreview",
            tableName: "PreviewItemView",
            replacementKey: "previewKey"
          )
        }
      }
    }
    .opacity(appState.searchVisible ? 1 : 0)
    .accessibilityHidden(!appState.searchVisible)
    .layoutPriority(1)
    .padding(.top, appState.quickSearchOnlyMode ? 0 : Popup.verticalPadding)
    .padding(.bottom, appState.quickSearchOnlyMode ? 0 : (theme?.panel?.sectionSpacing ?? 0))
    .animation(.default.speed(3), value: appState.navigator.leadSelection)
    .background(.clear)
    .frame(maxHeight: !appState.searchVisible ? 0 : nil, alignment: .top)
    .readHeight(appState, into: \.popup.headerHeight)
  }
}

private struct QuickSearchHeaderView: View {
  @FocusState.Binding var searchFocused: Bool
  @Binding var query: String

  @Environment(AppState.self) private var appState
  @Environment(\.integrationTheme) private var theme

  var body: some View {
    let search = theme?.search
    VStack(alignment: .leading, spacing: 0) {
      WindowDragArea()
        .frame(maxWidth: .infinity)
        .frame(height: 10)

      HStack(spacing: Popup.quickSearchRowSpacing) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 20, weight: .medium))
          .frame(width: Popup.quickSearchIconColumn, height: 24)
          .foregroundStyle(theme?.palette?.secondaryText?.color ?? .secondary)
          .accessibilityHidden(true)

        TextField("search_placeholder", text: $query)
          .focused($searchFocused)
          .focusOnPopupAttachment()
          .disableAutocorrection(true)
          .onChange(of: searchFocused) {
            if searchFocused {
              disableTextReplacementsInActiveFieldEditor()
            }
          }
          .lineLimit(1)
          .textFieldStyle(.plain)
          .frame(minWidth: 48, maxWidth: .infinity)
          .font(integrationFont(size: search?.fontSize, weight: search?.fontWeight, design: search?.fontDesign, defaultSize: 21)
                ?? .system(size: 21, weight: .regular))
          .foregroundStyle(theme?.searchText?.color ?? .primary)
          .onSubmit {
            let modifierFlags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifierFlags.contains(.shift) || modifierFlags.contains(.command) {
              appState.quickSearch.contextMenuResult = appState.quickSearch.selectedResult
            } else {
              appState.select(flags: .currentModifierFlags)
            }
          }

        if let selected = appState.quickSearch.selectedResult {
          Button {
            appState.quickSearch.record(query: query)
            selected.perform()
          } label: {
            ViewThatFits(in: .horizontal) {
              Text(selected.actionTitle)
                .fixedSize()
              Image(systemName: "return")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(theme?.palette?.accent?.color ?? .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.white.opacity(0.18), in: Capsule())
          }
          // Plain text fields expand eagerly; reserve enough space for the
          // action before proposing the remaining width to the field.
          .layoutPriority(1)
          .accessibilityLabel(Text(selected.actionTitle))
          .buttonStyle(.plain)
        }

        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.system(size: 15))
              .foregroundStyle(theme?.palette?.accent?.color ?? .secondary)
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text("search_clear_accessibility_label"))
        }
      }
      .padding(.horizontal, Popup.quickSearchRowInset)
      .frame(maxWidth: .infinity)
      .frame(minHeight: 48)
      .background(theme?.search?.background?.color ?? .white.opacity(0.08),
                  in: RoundedRectangle(cornerRadius: search?.cornerRadius ?? 12, style: .continuous))
    }
    .padding(.horizontal, theme?.panel?.horizontalPadding ?? Popup.quickSearchInset)
    .padding(.top, 2)
    .padding(.bottom, theme?.panel?.sectionSpacing ?? Popup.verticalSeparatorPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct WindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> WindowDragNSView {
    WindowDragNSView()
  }

  func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

final class WindowDragNSView: NSView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    true
  }

  override func mouseDown(with event: NSEvent) {
    window?.performDrag(with: event)
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .openHand)
  }
}
