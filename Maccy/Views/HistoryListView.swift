import Defaults
import SwiftUI

struct HistoryListView: View {
  @Binding var searchQuery: String
  @FocusState.Binding var searchFocused: Bool

  @Environment(AppState.self) private var appState
  @Environment(ModifierFlags.self) private var modifierFlags
  @Environment(\.scenePhase) private var scenePhase

  @Default(.pinTo) private var pinTo
  @Default(.previewDelay) private var previewDelay
  @Default(.showFooter) private var showFooter
  @State private var viewport: CGRect = .zero

  static func visibleSections(_ items: [HistoryItemDecorator]) -> (
    pinned: [HistoryItemDecorator], unpinned: [HistoryItemDecorator]
  ) {
    var pinned: [HistoryItemDecorator] = []
    var unpinned: [HistoryItemDecorator] = []
    for item in items where item.isVisible {
      if item.isPinned {
        pinned.append(item)
      } else {
        unpinned.append(item)
      }
    }
    return (pinned, unpinned)
  }

  private var pasteStackVisible: Bool {
    if let stack = appState.history.pasteStack,
       !stack.items.isEmpty {
      return true
    }
    return false
  }

  private var bottomPadding: CGFloat {
    return showFooter
      ? Popup.verticalSeparatorPadding
      : (Popup.verticalSeparatorPadding - 1)
  }

  private func topSeparator() -> some View {
    Divider()
      .padding(.horizontal, Popup.horizontalSeparatorPadding)
      .padding(.top, Popup.verticalSeparatorPadding)
  }

  @ViewBuilder
  private func bottomSeparator() -> some View {
    Divider()
      .padding(.horizontal, Popup.horizontalSeparatorPadding)
      .padding(.bottom, Popup.verticalSeparatorPadding)
  }

  @ViewBuilder
  private func separator() -> some View {
    Divider()
      .padding(.horizontal, Popup.horizontalSeparatorPadding)
      .padding(.vertical, Popup.verticalSeparatorPadding)
  }

  var body: some View {
    // Quick Search does not display history. Do not traverse it, or observe
    // every row, merely to compute separators for a different popup mode.
    let sections = Self.visibleSections(appState.quickSearchOnlyMode ? [] : appState.history.items)
    let pinnedItems = sections.pinned
    let unpinnedItems = sections.unpinned
    let pinsVisible = !pinnedItems.isEmpty
    let topPinsVisible = pinTo == .top && pinsVisible
    let bottomPinsVisible = pinTo == .bottom && pinsVisible
    let historyEmpty = unpinnedItems.isEmpty
    let topSeparatorVisible = !historyEmpty && (topPinsVisible || pasteStackVisible)
    let bottomSeparatorVisible = !historyEmpty && bottomPinsVisible
    let scrollTopPadding = appState.quickSearchOnlyMode ? 0 : Popup.verticalSeparatorPadding
    let scrollBottomPadding = appState.quickSearchOnlyMode
      ? Popup.quickSearchInset
      : (bottomSeparatorVisible ? Popup.verticalSeparatorPadding : bottomPadding)

    VStack(spacing: 0) {
      if !appState.quickSearchOnlyMode {
        if let stack = appState.history.pasteStack,
           !stack.items.isEmpty {
          PasteStackView(stack: stack)

          if topPinsVisible {
            separator()
          }
        }

        if topPinsVisible {
          PinsView(items: pinnedItems)
        }

        if topSeparatorVisible {
          topSeparator()
        } else if showFooter && historyEmpty {
          Spacer()
            .frame(height: Popup.verticalSeparatorPadding)
        }
      }
    }
    .padding(.top, appState.quickSearchOnlyMode || !(pasteStackVisible || topPinsVisible)
             ? 0 : Popup.verticalSeparatorPadding)
    .readHeight(appState, into: \.popup.extraTopHeight)

    ScrollView {
      ScrollViewReader { proxy in
        VStack(spacing: 0) {
          if !appState.quickSearch.results.isEmpty {
            QuickSearchResultsView()
              .padding(.bottom, appState.quickSearchOnlyMode ? 0 : Popup.verticalSeparatorPadding)
          }

          if !appState.quickSearchOnlyMode {
            MultipleSelectionListView(items: unpinnedItems) { previous, item, next, index in
              HistoryItemView(item: item, previous: previous, next: next, index: index)
            }
          }
        }
        .padding(.top, scrollTopPadding)
        .padding(.bottom, scrollBottomPadding)
        .environment(\.historyViewport, viewport)
        .onChange(of: appState.quickSearch.selectedResult?.id) { _, selection in
          guard appState.quickSearchOnlyMode, let selection else { return }
          proxy.scrollTo(selection)
        }
        .task(id: appState.navigator.scrollTarget) {
          guard appState.navigator.scrollTarget != nil else { return }

          try? await Task.sleep(for: .milliseconds(10))
          guard !Task.isCancelled else { return }

          if let selection = appState.navigator.scrollTarget {
            proxy.scrollTo(selection)
            appState.navigator.scrollTarget = nil
          }
        }
        .onChange(of: scenePhase) {
          if scenePhase == .active {
            searchFocused = true
            appState.navigator.isKeyboardNavigating = true
            if appState.quickSearchOnlyMode {
              appState.navigator.select(item: nil)
              appState.preview.cancelAutoOpen()
            } else {
              appState.navigator.select(item: appState.history.firstUnpinnedItem ?? appState.history.firstPinnedItem)
              appState.preview.enableAutoOpen()
              appState.preview.resetAutoOpenSuppression()
              appState.preview.startAutoOpen()
            }
          } else {
            modifierFlags.flags = []
            appState.navigator.isKeyboardNavigating = true
            appState.preview.cancelAutoOpen()
          }
        }
        // Calculate the total height inside a scroll view.
        .background {
          GeometryReader { geo in
            Color.clear
              .task(id: appState.popup.needsResize) {
                try? await Task.sleep(for: .milliseconds(10))
                guard !Task.isCancelled else { return }

                if appState.popup.needsResize {
                  appState.popup.resize(height: geo.size.height)
                }
              }
          }
        }
      }
      .contentMargins(.leading, 10, for: .scrollIndicators)
      .contentMargins(.top, scrollTopPadding, for: .scrollIndicators)
      .contentMargins(.bottom, scrollBottomPadding, for: .scrollIndicators)
    }
    .accessibilityIdentifier("history-scroll-view")
    .onGeometryChange(for: CGRect.self) { geometry in
      geometry.frame(in: .global)
    } action: { viewport = $0 }

    VStack(spacing: 0) {
      if !appState.quickSearchOnlyMode {
        if bottomSeparatorVisible {
          bottomSeparator()
        }

        if bottomPinsVisible {
          PinsView(items: pinnedItems)
        }
      }
    }
    .padding(.bottom, appState.quickSearchOnlyMode ? 0 : (bottomPinsVisible ? bottomPadding : 0))
    .readHeight(appState, into: \.popup.extraBottomHeight)
  }
}
