import Defaults
import QuartzCore
import SwiftUI

enum PopupPresentationAnimation {
  static let duration: TimeInterval = 0.08
  static let key = "popupPresentationFade"

  static func prepare(_ layer: CALayer, animated: Bool, reduceMotion: Bool) {
    reset(layer)
    guard animated, !reduceMotion else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = duration
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer.add(fade, forKey: key)
  }

  static func reset(_ layer: CALayer) {
    layer.removeAnimation(forKey: key)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = 1
    CATransaction.commit()
  }
}

// A floating popup with explicit keyboard activation and a saved insertion target.
class FloatingPanel<Content: View>: NSPanel, NSWindowDelegate, NSSharingServicePickerDelegate {
  var isPresented: Bool = false
  private(set) var targetApplication: NSRunningApplication?
  var statusBarButton: NSStatusBarButton?
  let onClose: () -> Void
  private let makeContent: () -> Content
  private let themedCornerRadius: () -> CGFloat?
  private let onOpen: () -> Void
  private lazy var testingFieldEditor = TestingClipboardFieldEditor()
  private var isClosing = false
  private var isResigningKey = false
  private var sharing: (picker: NSSharingServicePicker, previousLevel: NSWindow.Level)?

  func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
    AppDelegate.isTesting ? testingFieldEditor : nil
  }

  private var isQuickSearchMode: Bool {
    AppState.shared.quickSearchOnlyMode
      && !AppState.shared.characterPickerMode
      && !AppState.shared.colorPickerMode
  }

  override var isMovable: Bool {
    get { AppState.shared.quickSearchOnlyMode || Defaults[.popupPosition] != .statusItem }
    set {}
  }

  init(
    contentRect: NSRect,
    identifier: String = "",
    statusBarButton: NSStatusBarButton? = nil,
    themedCornerRadius: @escaping () -> CGFloat? = { nil },
    onOpen: @escaping () -> Void = {},
    onClose: @escaping () -> Void,
    view: @escaping () -> Content
  ) {
    self.onClose = onClose
    self.makeContent = view
    self.themedCornerRadius = themedCornerRadius
    self.onOpen = onOpen

    super.init(
        contentRect: contentRect,
        // open() explicitly activates the application. Use an activating panel
        // so AppKit and WindowServer agree about keyboard ownership; a
        // nonactivating panel uses a separate keyboard-focus handoff.
        styleMask: [.resizable, .closable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )

    self.statusBarButton = statusBarButton
    self.identifier = NSUserInterfaceItemIdentifier(identifier)

    Defaults[.windowSize] = contentRect.size
    delegate = self

    animationBehavior = .none
    isFloatingPanel = true
    becomesKeyOnlyIfNeeded = false
    // Chrome autofill uses window layer 999; screenSaver (1000) sits just above it
    // while still covering status items / Spotlight. See #1403.
    level = .screenSaver
    collectionBehavior = [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary]
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isMovableByWindowBackground = true
    hidesOnDeactivate = false
    backgroundColor = .clear
    titlebarSeparatorStyle = .none

    // Hide all traffic light buttons
    standardWindowButton(.closeButton)?.isHidden = true
    standardWindowButton(.miniaturizeButton)?.isHidden = true
    standardWindowButton(.zoomButton)?.isHidden = true

    // NSWindow initially supplies an empty AppKit content view.
    contentView = nil
    prepareContent()
  }

  // The panel and its saved geometry outlive individual presentations. The
  // hosting tree must not: SwiftUI keeps lazy rows, state and rendered images
  // alive even after NSWindow.close() merely hides the reusable panel.
  func prepareContent() {
    guard contentView == nil else { return }
    contentView = NSHostingView(
      rootView: makeContent()
        // The safe area is ignored because the title bar still interferes with the geometry
        .ignoresSafeArea()
        .gesture(DragGesture()
          .onEnded { [weak self] _ in
            self?.saveWindowPosition()
        })
    )
    contentView?.wantsLayer = true
    contentView?.layer?.cornerRadius = themedCornerRadius() ?? (Popup.cornerRadius + Popup.horizontalPadding)
  }

  func toggle(height: CGFloat, at popupPosition: PopupPosition = Defaults[.popupPosition]) {
    if isPresented {
      close()
    } else {
      open(height: height, at: popupPosition)
    }
  }

  func open(
    height: CGFloat,
    at popupPosition: PopupPosition = Defaults[.popupPosition],
    frame requestedFrame: NSRect? = nil
  ) {
    prepareContent()
    let isOpening = !isPresented
    if isOpening {
      let frontmost = NSWorkspace.shared.frontmostApplication
      // A rapid reopen can arrive before the previous activation handoff has
      // completed. Retain the external target instead of replacing it with us.
      if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
        targetApplication = frontmost
      } else if targetApplication?.isTerminated == true {
        targetApplication = nil
      }
    }
    let size = Defaults[.windowSize]
    let minimumHeight = AppState.shared.popup.minimumHeight
    let historySize = NSSize(width: size.width, height: max(min(height, size.height), minimumHeight))
    let fittedFrame = requestedFrame ?? popupPosition.frame(size: historySize, statusBarButton: statusBarButton)
    if requestedFrame == nil {
      AppState.shared.preview.constrainContentWidth(to: fittedFrame.width)
    }
    setFrame(fittedFrame, display: true)
    updateCornerRadius()
    contentView?.layer?.masksToBounds = true
    if let layer = contentView?.layer {
      PopupPresentationAnimation.prepare(
        layer,
        animated: !isPresented && !AppState.shared.colorPickerMode,
        reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      )
    }
    isPresented = true
    if isOpening { onOpen() }
    orderFrontRegardless()
    NSApp.activate(ignoringOtherApps: true)
    focusForKeyboard()
    // A mode change can attach its SwiftUI input on the next main-loop turn.
    // No timed delay, and never reclaim focus after the panel has closed.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.isPresented, self.isKeyWindow else { return }
      self.focusSearchInput()
    }

    if requestedFrame == nil && popupPosition == .statusItem {
      DispatchQueue.main.async {
        self.statusBarButton?.isHighlighted = true
      }
    }
  }

  func updateCornerRadius() {
    contentView?.layer?.cornerRadius = themedCornerRadius() ?? (AppState.shared.quickSearchOnlyMode
      ? 20
      : Popup.cornerRadius + Popup.horizontalPadding)
  }

  func focusForKeyboard() {
    guard isPresented, sharing == nil, NSApp.modalWindow == nil, NSApp.alertWindow?.isVisible != true else { return }
    if !isKeyWindow {
      makeKeyAndOrderFront(nil)
      if !isKeyWindow { makeKey() }
    }
    focusSearchInput()
  }

  func presentSharePicker(items: [Any]) {
    guard isPresented, sharing == nil, let view = contentView else { return }
    let picker = NSSharingServicePicker(items: items)
    picker.delegate = self
    // The picker can outlive show(). Keep its anchor visible below it until dismissal.
    sharing = (picker, level)
    level = .normal
    let rect = NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
    picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
  }

  func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
    guard let sharing, sharing.picker === picker else { return }
    self.sharing = nil
    if service != nil || !NSApp.isActive {
      close(restoringTarget: false)
    }
    level = sharing.previousLevel
  }

  func verticallyResize(to newHeight: CGFloat) {
    guard isPresented, abs(frame.height - newHeight) > 1 else {
      return
    }

    let visible = screen?.visibleFrame
    // Keep the search edge attached when content grows. At the bottom edge,
    // prefer the available height over pushing the anchor off its screen.
    let availableHeight = visible.map { max(0, frame.maxY - $0.minY) } ?? newHeight
    let fittedHeight = min(newHeight, availableHeight)
    guard abs(frame.height - fittedHeight) > 1 else { return }
    let newFrame = NSRect(x: frame.minX, y: frame.maxY - fittedHeight, width: frame.width, height: fittedHeight)

    NSAnimationContext.runAnimationGroup { (context) in
      context.duration = 0.2
      animator().setFrame(newFrame, display: true)
    }
  }

  func determinePreviewPlacement() {
    let preview = AppState.shared.preview
    guard !preview.state.isOpen else { return }
    let newSize = preview.computeSizeWithPreview(frame.size, state: .open)
    preview.placement = preview.computePlacement(window: self, for: newSize)
  }

  func saveWindowPosition() {
    if isQuickSearchMode {
      Defaults[.quickSearchWindowPosition] = frame.origin
      Defaults[.quickSearchWindowPositionSet] = true
      return
    }

    if let screenFrame = screen?.visibleFrame {
      // Only store the size of the window without the preview
      let width = AppState.shared.preview.contentWidth

      let anchorX = frame.minX + width / 2 - screenFrame.minX
      let anchorY = frame.maxY - screenFrame.minY
      Defaults[.windowPosition] = NSPoint(x: anchorX / screenFrame.width, y: anchorY / screenFrame.height)
    }
  }

  func saveWindowFrame(frame: NSRect) {
    if isQuickSearchMode {
      Defaults[.quickSearchWindowSize] = frame.size
      Defaults[.quickSearchWindowPosition] = frame.origin
      Defaults[.quickSearchWindowPositionSet] = true
      return
    }

    Defaults[.windowSize] = frame.size
    saveWindowPosition()
  }

  func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
    let preview = AppState.shared.preview

    if inLiveResize && !AppState.shared.quickSearchOnlyMode && preview.resizingMode == .none {
      let screenPoint = NSEvent.mouseLocation
      let windowPoint = convertPoint(fromScreen: screenPoint)
      let location: SlideoutPlacement = windowPoint.x <= frame.width / 2 ? .left : .right
      if (location == preview.placement) && preview.state == .open {
        preview.startResize(mode: .slideout)
      } else {
        preview.startResize(mode: .content)
      }
    }

    var finalFrameSize = frameSize
    var minContent = preview.minimumContentWidth
    var minPreview = 0.0

    if inLiveResize && preview.resizingMode != .none {
      if preview.resizingMode == .content && preview.state == .open {
        minPreview = preview.slideoutWidth
      }
      if preview.resizingMode == .slideout {
        minPreview = preview.minimumSlideoutWidth
        minContent = preview.contentWidth
      }
    }
    finalFrameSize.width = max(finalFrameSize.width, minContent + minPreview)

    if inLiveResize && !AppState.shared.quickSearchOnlyMode && !AppState.shared.preview.state.isAnimating {
      var size = frameSize
      // Only store the size of the window without the preview
      size.width = AppState.shared.preview.contentWidth
      saveWindowFrame(frame: NSRect(origin: frame.origin, size: size))
    }

    let minimumHeight = AppState.shared.popup.minimumHeight
    finalFrameSize.height = max(finalFrameSize.height, minimumHeight)

    return finalFrameSize
  }

  func windowWillMove(_ notification: Notification) {
    determinePreviewPlacement()
  }

  func windowDidMove(_ notification: Notification) {
    determinePreviewPlacement()
    if isQuickSearchMode {
      saveWindowPosition()
    }
  }

  func windowWillStartLiveResize(_ notification: Notification) {
    AppState.shared.preview.cancelAutoOpen()
  }

  func windowDidEndLiveResize(_ notification: Notification) {
    AppState.shared.preview.startAutoOpen()
    AppState.shared.preview.endResize()
    if isQuickSearchMode {
      saveWindowFrame(frame: frame)
    } else if !AppState.shared.preview.state.isAnimating {
      var contentFrame = frame
      contentFrame.size.width = AppState.shared.preview.contentWidth
      saveWindowFrame(frame: contentFrame)
    }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    focusSearchInput()
    AppState.shared.preview.enableAutoOpen()

    if !AppState.shared.quickSearchOnlyMode && AppState.shared.navigator.leadHistoryItem != nil {
      AppState.shared.preview.startAutoOpen()
    }
  }

  private func focusSearchInput() {
    guard !AppState.shared.colorPickerMode else { return }
    focusPopupSearchField(in: self)
  }

  func windowDidResignKey(_ notification: Notification) {
    AppState.shared.preview.disableAutoOpen()
  }

  // Close automatically when out of focus, e.g. outside click.
  override func resignKey() {
    isResigningKey = true
    defer { isResigningKey = false }
    super.resignKey()
    // A confirmation or the share picker can temporarily take keyboard focus.
    if isPresented, !isClosing, sharing == nil, NSApp.alertWindow == nil {
      close()
    }
  }

  override func close() {
    close(restoringTarget: true)
  }

  // A replacement window in this app should not briefly re-activate the
  // clipboard panel's insertion target as the old panel closes.
  func close(restoringTarget: Bool) {
    guard !isClosing else { return }
    isClosing = true
    defer { isClosing = false }
    if let active = sharing {
      sharing = nil
      active.picker.delegate = nil
      active.picker.close()
      level = active.previousLevel
    }
    let restoreTarget = restoringTarget && isPresented && !isResigningKey && !AppDelegate.isTesting
      && NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    isPresented = false
    // Finish the old editing session before resetting SwiftUI's search state.
    // A reopened panel must start a fresh field editor, not append to its stale text.
    endEditing(for: nil)
    if let layer = contentView?.layer { PopupPresentationAnimation.reset(layer) }
    super.close()
    // Let activation overlap teardown of the hosting tree and its glyphs.
    if restoreTarget, let targetApplication, !targetApplication.isTerminated {
      targetApplication.activate(options: [])
    }
    contentView = nil
    AppState.shared.preview.state = .closed
    statusBarButton?.isHighlighted = false
    onClose()
  }

  // Allow text inputs inside the panel can receive focus
  override var canBecomeKey: Bool {
    return true
  }
}
