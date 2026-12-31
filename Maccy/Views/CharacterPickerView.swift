import AppKit
import SwiftUI

struct CharacterPickerView: View {
  @State private var catalog = UnicodeCatalog.shared
  @State private var model = CharacterPickerModel()
  @State private var query = ""
  @State private var variantPopover = CharacterVariantsPopoverController()
  @State private var targetApplication: NSRunningApplication?
  @State private var loadAttempt = 0
  @FocusState.Binding var searchFocused: Bool

  var body: some View {
    VStack(spacing: 8) {
      WindowDragArea()
        .frame(maxWidth: .infinity)
        .frame(height: 10)

      TextField("Search emoji and Unicode characters", text: $query)
        .focused($searchFocused)
        .focusOnPopupAttachment()
        .disableAutocorrection(true)
        .onChange(of: searchFocused) {
          if searchFocused { disableTextReplacementsInActiveFieldEditor() }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 20))
        .padding(12)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12)

      ZStack {
        CharacterGridView(
          model: model, favorites: catalog.favoriteItems, recents: catalog.recentItems,
          isSearching: !query.isEmpty,
          select: select, copy: copy,
          showVariants: { item, anchor in
            variantPopover.present(item: item, from: anchor, select: select, copy: copy)
          },
          toggleFavorite: catalog.toggleFavorite,
          removeRecent: catalog.removeRecent
        )
        if model.isLoading {
          ProgressView()
        } else if model.failed {
          VStack {
            Text("Unable to load characters.")
            Button("Retry") { loadAttempt += 1 }
          }
          .padding()
          .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        }
      }
    }
    .task(id: "\(loadAttempt):\(query):\(catalog.skinTone.rawValue)") { await model.load(query: query) }
    .onChange(of: catalog.skinTone) { _, _ in variantPopover.dismiss() }
    .onAppear {
      searchFocused = true
      targetApplication = AppState.shared.characterPickerTargetApplication
        ?? NSWorkspace.shared.frontmostApplication
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
      guard let window = $0.object as? NSWindow,
            window.identifier?.rawValue == Bundle.main.bundleIdentifier else { return }
      searchFocused = true
    }
    .onDisappear {
      model.reset()
      variantPopover.dismiss()
      Task { await catalog.releaseMemory() }
    }
    .onExitCommand { AppState.shared.popup.close() }
  }

  private func select(_ item: UnicodeCharacter) {
    let catalog = self.catalog
    catalog.refreshSkinTone()
    let item = catalog.applyingSkinTone(to: item)
    variantPopover.dismiss()
    CharacterInsertion.insert(item.value, target: targetApplication) {
      AppState.shared.popup.close()
    }
    // Start the focus handoff before updating recents and writing preferences.
    catalog.record(item)
  }

  private func copy(_ item: UnicodeCharacter) {
    catalog.refreshSkinTone()
    let item = catalog.applyingSkinTone(to: item)
    catalog.record(item)
    Clipboard.shared.copyInMaccy(item.value)
  }
}

@MainActor
private final class CharacterVariantsPopoverController: NSObject, NSPopoverDelegate {
  private var popover: NSPopover?

  func present(
    item: UnicodeCharacter,
    from anchor: NSView,
    select: @escaping (UnicodeCharacter) -> Void,
    copy: @escaping (UnicodeCharacter) -> Void
  ) {
    dismiss()

    let popover = NSPopover()
    popover.behavior = .transient
    popover.delegate = self
    popover.animates = true
    popover.contentViewController = NSHostingController(
      rootView: CharacterVariantsView(
        item: item,
        select: { [weak self] variant in
          self?.dismiss()
          select(variant)
        },
        copy: copy
      )
    )
    // Keep the popover beside the source cell. The SwiftUI content grows a
    // scroll view when a group has more variants than fit in this area.
    popover.contentSize = NSSize(width: 280, height: 140)
    self.popover = popover
    // Prefer a side when the strip fits there. Otherwise use the larger
    // vertical gap. This keeps the popover close to the source cell even for
    // cells in the middle of a narrow picker window.
    let edge = preferredEdge(for: anchor, popoverSize: popover.contentSize)
    let anchorRect: NSRect
    switch edge {
    case .maxX:
      anchorRect = NSRect(x: anchor.bounds.maxX - 1, y: anchor.bounds.midY - 1, width: 2, height: 2)
    case .minX:
      anchorRect = NSRect(x: anchor.bounds.minX - 1, y: anchor.bounds.midY - 1, width: 2, height: 2)
    case .maxY:
      anchorRect = NSRect(x: anchor.bounds.midX - 1, y: anchor.bounds.maxY - 1, width: 2, height: 2)
    case .minY:
      anchorRect = NSRect(x: anchor.bounds.midX - 1, y: anchor.bounds.minY - 1, width: 2, height: 2)
    @unknown default:
      anchorRect = anchor.bounds
    }
    popover.show(relativeTo: anchorRect, of: anchor, preferredEdge: edge)
  }

  private func preferredEdge(for anchor: NSView, popoverSize: NSSize) -> NSRectEdge {
    guard let window = anchor.window,
          let screen = window.screen ?? NSScreen.main else { return .maxY }
    let inWindow = anchor.convert(anchor.bounds, to: nil)
    let onScreen = window.convertToScreen(inWindow)
    let visible = screen.visibleFrame
    let gap: CGFloat = 12
    if visible.maxX - onScreen.maxX >= popoverSize.width + gap { return .maxX }
    if onScreen.minX - visible.minX >= popoverSize.width + gap { return .minX }
    let topGap = visible.maxY - onScreen.maxY
    let bottomGap = onScreen.minY - visible.minY
    if topGap >= bottomGap, topGap >= popoverSize.height + gap { return .maxY }
    if bottomGap >= popoverSize.height + gap { return .minY }
    return topGap >= bottomGap ? .maxY : .minY
  }

  func dismiss() {
    popover?.close()
    popover = nil
  }

  func popoverDidClose(_ notification: Notification) {
    popover = nil
  }
}

private struct CharacterVariantsView: View {
  let item: UnicodeCharacter
  let select: (UnicodeCharacter) -> Void
  let copy: (UnicodeCharacter) -> Void
  @State private var variants: [UnicodeCharacter] = []
  @State private var isLoading = true

  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 46))], spacing: 6) {
        ForEach(variants) { variant in
          Button { select(variant) } label: {
            Text(variant.value).font(.system(size: 25)).frame(maxWidth: .infinity, minHeight: 46)
          }
          .buttonStyle(.plain)
          .help(variant.name)
          .contextMenu {
            Button("Insert") { select(variant) }
            Button("Copy") { copy(variant) }
            Button(UnicodeCatalog.shared.isFavorite(variant) ? "Unpin" : "Pin") {
              UnicodeCatalog.shared.toggleFavorite(variant)
            }
          }
        }
      }
      .padding(10)
    }
    .frame(width: 280, height: min(320, CGFloat(max(1, (variants.count + 4) / 5)) * 52 + 20))
    .overlay { if isLoading { ProgressView() } }
    .task(id: item.id) {
      isLoading = true
      let items = await UnicodeCatalog.shared.variants(of: item)
      guard !Task.isCancelled else { return }
      // The picker cell already shows the selected variant. Offer only the
      // remaining choices in the long-press/right-click popover.
      variants = items.filter { $0.value != item.value }
      isLoading = false
    }
  }
}
