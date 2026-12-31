import AppKit
import Defaults
import KeyboardShortcuts
import Observation

enum PopupState {
  // Default; shortcut will toggle the popup
  case toggle
  // In this mode, every additional press of the main key
  // will cycle to the next item in the paste history list.
  // Releasing the modifier keys will accept selection and close the popup
  case cycle
  // Transition state when the shortcut is first pressed and
  // we don't know whether we are in "toggle" or "cycle" mode.
  case opening
}

@Observable
class Popup {
  enum Shortcut {
    case history
    case quickSearch
    case characterPicker
  }

  static let verticalSeparatorPadding: CGFloat = 6
  static let horizontalSeparatorPadding = 6.0
  static let verticalPadding: CGFloat = 5
  static let horizontalPadding: CGFloat = 5
  static let quickSearchInset: CGFloat = 12
  static let quickSearchRowInset: CGFloat = 10
  static let quickSearchRowSpacing: CGFloat = 9
  static let quickSearchIconColumn: CGFloat = 32
  static let minimumPreviewHeight: CGFloat = 150
  // Radius used for items inset by the padding. Ensures they visually have the same curvature
  // as the menu.
  static let cornerRadius: CGFloat = if #available(macOS 26.0, *) {
    7
  } else {
    4
  }

  static let itemHeight: CGFloat = if #available(macOS 26.0, *) {
    24
  } else {
    22
  }

  var needsResize = false
  // Start from the user's saved window size. The content measurement is
  // allowed to grow the window, but must not collapse it during opening.
  var height: CGFloat = Defaults[.windowSize].height
  var headerHeight: CGFloat = 0
  var extraTopHeight: CGFloat = 0
  var extraBottomHeight: CGFloat = 0
  var footerHeight: CGFloat = 0

  var minimumHeight: CGFloat {
    if AppState.shared.quickSearchOnlyMode {
      return min(180, PopupPosition.quickSearchFrame().height)
    }

    // Reserve space for 3 items
    return suitableHeight(for: 3 * Popup.itemHeight)
  }

  private var eventsMonitor: Any?

  var state: PopupState = .toggle

  init() {
    initEventsMonitor()
    guard !AppDelegate.isUnitTesting else { return }
    KeyboardShortcuts.onKeyDown(for: .popup) { [weak self] in
      self?.handleShortcut(.history)
    }
    KeyboardShortcuts.onKeyDown(for: .quickSearch) { [weak self] in
      self?.handleShortcut(.quickSearch)
    }
    KeyboardShortcuts.onKeyDown(for: .characterPicker) { [weak self] in
      self?.handleShortcut(.characterPicker)
    }
  }

  func handleShortcut(_ shortcut: Shortcut) {
    // KeyboardShortcuts invokes us inside Carbon's hot-key event handler.
    // Finish that event before asking the panel to take keyboard
    // focus. This is a main-loop handoff, not a timed focus delay.
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      switch shortcut {
      case .history:
        self.handleFirstKeyDown()
      case .quickSearch:
        self.handleQuickSearchKeyDown()
      case .characterPicker:
        self.handleCharacterPickerKeyDown()
      }
    }
  }

  deinit {
    deinitEventsMonitor()
  }

  func initEventsMonitor() {
    guard eventsMonitor == nil else { return }

    self.eventsMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.flagsChanged, .keyDown],
      handler: handleEvent
    )
  }

  func deinitEventsMonitor() {
    guard let eventsMonitor else { return }

    NSEvent.removeMonitor(eventsMonitor)
  }

  func open(height: CGFloat, at popupPosition: PopupPosition = Defaults[.popupPosition]) {
    AppState.shared.cancelSnippetPreparation()
    let isCharacterPicker = AppState.shared.characterPickerMode
    let isColorPicker = AppState.shared.colorPickerMode
    let isPicker = isCharacterPicker || isColorPicker
    let isQuickSearch = AppState.shared.quickSearchOnlyMode && !isPicker
    let requestedFrame: NSRect?

    if isPicker {
      let pickerSize = isColorPicker ? PopupPosition.colorPickerSize() : PopupPosition.spotlightSize()
      requestedFrame = PopupPosition.spotlightFrame(size: pickerSize)
    } else if isQuickSearch {
      requestedFrame = PopupPosition.quickSearchFrame()
    } else {
      requestedFrame = nil
    }

    AppState.shared.appDelegate?.panel.open(
      height: max(height, Defaults[.windowSize].height),
      at: popupPosition,
      frame: requestedFrame
    )

    // A resize request may have been raised while the panel was closed. Toggle
    // it after opening so GeometryReader measures the visible content again.
    needsResize = false
    DispatchQueue.main.async { [weak self] in
      self?.needsResize = true
      // Ancillary command discovery must not precede showing and focusing
      // the panel. Pickers never display Apple Shortcuts results.
      guard !isPicker, !AppDelegate.isTesting, self?.isClosed() == false,
            !AppState.shared.characterPickerMode, !AppState.shared.colorPickerMode else { return }
      AppleShortcutsStore.shared.refreshOnOpen()
    }
  }

  func reset() {
    state = .toggle
    AppState.shared.quickSearchOnlyMode = false
    AppState.shared.characterPickerMode = false
    AppState.shared.characterPickerTargetApplication = nil
    AppState.shared.colorPickerMode = false
    AppState.shared.history.resetSearch()
    extraTopHeight = 0
    extraBottomHeight = 0
    footerHeight = 0
    if !AppDelegate.isUnitTesting { KeyboardShortcuts.enable(.popup) }
  }

  func close() {
    if let panel = AppState.shared.appDelegate?.panel {
      panel.close()  // close() calls reset, including outside clicks and Escape.
    } else {
      reset()
    }
  }

  func isClosed() -> Bool {
    AppState.shared.appDelegate?.panel?.isPresented != true
  }

  func preferredHeight(for newHeight: CGFloat) -> CGFloat {
    var height = newHeight

    var minHeight = self.minimumHeight
    // If the preview is non-empty make sure the window accomodates for it to be visible.
    if AppState.shared.preview.state.isOpen && AppState.shared.navigator.leadSelection != nil {
      minHeight = max(minHeight, Self.minimumPreviewHeight)
    }
    minHeight = max(headerHeight + Self.verticalPadding, minHeight)

    height = max(height, minHeight)
    let maximumHeight: CGFloat
    if AppState.shared.characterPickerMode || AppState.shared.colorPickerMode {
      maximumHeight = AppState.shared.colorPickerMode
        ? PopupPosition.colorPickerSize().height
        : PopupPosition.spotlightSize().height
    } else if AppState.shared.quickSearchOnlyMode {
      maximumHeight = PopupPosition.quickSearchFrame().height
    } else {
      maximumHeight = Defaults[.windowSize].height
    }
    height = min(height, maximumHeight)
    return height
  }

  private func suitableHeight(for historyListHeight: CGFloat) -> CGFloat {
    return historyListHeight + headerHeight + extraTopHeight + extraBottomHeight + footerHeight
  }

  func resize(height: CGFloat) {
    guard height > 0,
          let panel = AppState.shared.appDelegate?.panel,
          panel.isPresented else {
      return
    }

    let measuredHeight = suitableHeight(for: height)
    let targetHeight = preferredHeight(for: measuredHeight)

    // Geometry can temporarily report only the currently realized part of a
    // lazy list. Never turn that transient, smaller measurement into a window
    // collapse while the popup is opening or updating its contents.
    guard targetHeight >= panel.frame.height - 1 else {
      needsResize = false
      return
    }

    self.height = measuredHeight
    panel.verticallyResize(to: targetHeight)
    needsResize = false
  }

  private func handleFirstKeyDown() {
    if isClosed() {
      AppState.shared.quickSearchOnlyMode = false
      open(height: height)
      state = .opening
      // Handle events via eventsMonitor. Re-enable on popup close.
      if !AppDelegate.isUnitTesting { KeyboardShortcuts.disable(.popup) }
      return
    }

    // Maccy was not opened via shortcut. We assume toggle mode and close it
    close()
  }

  private func handleQuickSearchKeyDown() {
    if isClosed() {
      AppState.shared.quickSearchOnlyMode = true
      AppState.shared.history.searchQuery = ""
      footerHeight = 0
      open(height: height)
    } else if AppState.shared.quickSearchOnlyMode {
      close()
    }
  }

  private func handleCharacterPickerKeyDown() {
    if isClosed() {
      AppState.shared.characterPickerTargetApplication = AppState.shared.insertionTargetApplication
      AppState.shared.quickSearchOnlyMode = true
      AppState.shared.characterPickerMode = true
      AppState.shared.colorPickerMode = false
      AppState.shared.history.searchQuery = ""
      footerHeight = 0
      open(height: height)
    } else if AppState.shared.characterPickerMode {
      close()
    }
  }

  func showColorPicker(color: ColorValue? = nil) {
    AppState.shared.colorPickerInitialColor = color
    let present = { [weak self] in
      guard let self else { return }
      AppState.shared.quickSearchOnlyMode = true
      AppState.shared.characterPickerMode = false
      AppState.shared.colorPickerMode = true
      AppState.shared.history.searchQuery = ""
      self.footerHeight = 0
      self.open(height: self.height)
    }

    if isClosed() {
      present()
    } else {
      close()
      DispatchQueue.main.async(execute: present)
    }
  }

  private func handleEvent(_ event: NSEvent) -> NSEvent? {
    switch event.type {
    case .keyDown:
      return handleKeyDown(event)
    case .flagsChanged:
      return handleFlagsChanged(event)
    default:
      return event
    }
  }

  func handleKeyDown(_ event: NSEvent, shortcut: KeyboardShortcuts.Shortcut? = KeyboardShortcuts.Name.popup.shortcut) -> NSEvent? {
    // The panel may miss modifier releases while taking keyboard focus.
    // Never let stale opening/cycle state consume ordinary search input.
    guard let shortcut, event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      == shortcut.modifiers.intersection(.deviceIndependentFlagsMask) else {
      state = .toggle
      return event
    }

    if shortcut.key?.rawValue == Int(event.keyCode) {
      if let item = History.shared.pressedShortcutItem {
        AppState.shared.navigator.select(item: item)
        let modifierFlags = NSEvent.ModifierFlags.currentModifierFlags
        Task { @MainActor in
          AppState.shared.history.select(item, flags: modifierFlags)
        }
        return nil
      }

      if state == .opening {
        state = .cycle
        // Next 'if' will highlight next item and then return nil
      }

      if state == .cycle {
        AppState.shared.navigator.highlightNext(allowCycle: true)
        return nil
      }

      if state == .toggle {
        close()
        return nil
      }
    }

    return event
  }

  private func handleFlagsChanged(_ event: NSEvent) -> NSEvent? {
    // If we are in cycle mode, releasing modifiers triggers a selection
    if state == .cycle && allModifiersReleased(event) {
      let modifierFlags = NSEvent.ModifierFlags.currentModifierFlags
      DispatchQueue.main.async {
        AppState.shared.select(flags: modifierFlags)
      }
      return nil
    }

    // Otherwise if in opening mode, enter toggle mode
    if state == .opening && allModifiersReleased(event) {
      state = .toggle
      return event
    }

    return event
  }

  private func allModifiersReleased(_ event: NSEvent) -> Bool {
    return event.modifierFlags.isDisjoint(with: .deviceIndependentFlagsMask)
  }
}
