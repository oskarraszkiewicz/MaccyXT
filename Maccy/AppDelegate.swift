import Defaults
import KeyboardShortcuts
import Observation
import Sparkle
import SwiftUI

@MainActor @Observable
final class IntegrationAppearance {
  private(set) var theme: IntegrationTheme?
  private(set) var artwork: CGImage?
  private(set) var iconPixels: [String: CGImage] = [:]
  @ObservationIgnored private var refreshTask: Task<Void, Never>?

  func startRefreshing(
    interval: Duration = .milliseconds(750),
    notifyOnFirstRead: Bool = false,
    read: @escaping @Sendable () -> IntegrationTheme.Selection = { IntegrationTheme.readSelection() },
    onChange: @escaping @MainActor () -> Void
  ) {
    stopRefreshing()
    refreshTask = Task { [weak self] in
      var firstRead = true
      repeat {
        let (selection, assets) = await Task.detached(priority: .utility) {
          let selection = read()
          return (selection, IntegrationIconPresentation.readPixels(selection.theme?.icons?.assetIDs ?? []))
        }.value
        guard !Task.isCancelled, self != nil else { return }
        let changed = self?.theme != selection.theme
        let oldAssets = self?.iconPixels ?? [:]
        let iconsChanged = assets.count != oldAssets.count || assets.contains { id, bitmap in oldAssets[id] !== bitmap }
        if iconsChanged { self?.iconPixels = assets }
        let imageSettings = selection.theme?.panel?.image
        if changed || (firstRead && imageSettings != nil) {
          if firstRead || self?.theme?.panel?.image?.jpeg != imageSettings?.jpeg {
            if let imageSettings {
              let image = await Task.detached(priority: .utility) {
                imageSettings.makeImage()
              }.value
              guard !Task.isCancelled else { return }
              self?.artwork = image
            } else {
              self?.artwork = nil
            }
          }
        }
        if changed { self?.theme = selection.theme }
        if changed || iconsChanged || (notifyOnFirstRead && firstRead) { onChange() }
        firstRead = false
        guard selection.isOptedIn else { return }
        do { try await Task.sleep(for: interval) } catch { return }
      } while !Task.isCancelled
    }
  }

  func stopRefreshing() {
    refreshTask?.cancel()
    refreshTask = nil
    artwork = nil
    iconPixels = [:]
  }
}

class AppDelegate: NSObject, NSApplicationDelegate {
  static let isTesting = CommandLine.arguments.contains("enable-testing")
    || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
  // Only the UI runner supplies a named pasteboard and drives global shortcuts.
  static let isUnitTesting = isTesting && ProcessInfo.processInfo.environment["MACCY_TEST_PASTEBOARD"] == nil
  var panel: FloatingPanel<ContentView>!
  let updaterController: SPUStandardUpdaterController
  private var onboardingWindowController: OnboardingWindowController?
  private var toastPanel: NSPanel?
  private var toastDismissTask: Task<Void, Never>?
  @MainActor private lazy var integrationAppearance = IntegrationAppearance()
  @MainActor private var statusIconStyle: IntegrationTheme.Icons.Style?
  @MainActor private var statusIconPixels: [String: CGImage] = [:]
  @MainActor private var statusIconTask: Task<Void, Never>?

  override init() {
    updaterController = SPUStandardUpdaterController(
      startingUpdater: !Self.isTesting,
      updaterDelegate: nil,
      userDriverDelegate: nil
    )
    super.init()
  }

  @objc
  private lazy var statusItem: NSStatusItem = {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    // The visibility preference is the only supported way to hide the item.
    // Allowing removal lets the system/user remove it while the app remains alive.
    statusItem.behavior = []
    statusItem.button?.action = #selector(performStatusItemClick)
    statusItem.button?.image = Defaults[.menuIcon].image
    statusItem.button?.imagePosition = .imageLeft
    statusItem.button?.target = self
    statusItem.isVisible = !Self.isUnitTesting && Defaults[.showInStatusBar]
    return statusItem
  }()

  // Base accessibility label for the status item; kept separate from the optional
  // dynamic `title` (recent copy text) so VoiceOver always announces something
  // meaningful even when that preference is off or the app is disabled.
  private func updateStatusItemAccessibilityLabel() {
    let base = NSLocalizedString("status_item_accessibility_label", comment: "")
    statusItem.button?.setAccessibilityLabel(
      isStatusItemDisabled ? "\(base) — \(NSLocalizedString("status_item_disabled_accessibility_suffix", comment: ""))" : base
    )
  }

  private var isStatusItemDisabled: Bool {
    Defaults[.ignoreEvents] || Defaults[.enabledPasteboardTypes].isEmpty
  }

  func applicationWillFinishLaunching(_ notification: Notification) { // swiftlint:disable:this function_body_length
    if Self.isTesting {
      // Start from a clean slate for the isolated testing preferences.
      UserDefaults.standard.removePersistentDomain(forName: Defaults.Keys.testingSuiteName)
    }

    // Finish opening (or recovering) the store before timers and observers
    // can re-enter it from a modal recovery prompt.
    _ = Storage.shared

    // Bridge FloatingPanel via AppDelegate.
    AppState.shared.appDelegate = self

    Clipboard.shared.onNewCopyAsync({ item in
      do { _ = try await History.shared.addPrepared(item) }
      catch is CancellationError { }
      catch { Storage.shared.report(error) }
    }, fallback: { History.shared.add($0) })
    Clipboard.shared.start()

    Task {
      for await _ in Defaults.updates(.clipboardCheckInterval, initial: false) {
        Clipboard.shared.restart()
      }
    }

    Task {
      for await value in Defaults.updates(.showInStatusBar, initial: true) {
        statusItem.isVisible = !Self.isUnitTesting && value
      }
    }

    Task {
      for await _ in Defaults.updates(.menuIcon, initial: false) {
        updateStatusItemIcon()
      }
    }

    synchronizeMenuIconText()
    Task {
      for await value in Defaults.updates(.showRecentCopyInMenuBar) {
        if value {
          statusItem.button?.title = AppState.shared.menuIconText
        } else {
          statusItem.button?.title = ""
        }
      }
    }

    updateStatusItemAccessibilityLabel()

    Task {
      for await _ in Defaults.updates(.ignoreEvents) {
        statusItem.button?.appearsDisabled = isStatusItemDisabled
        updateStatusItemAccessibilityLabel()
      }
    }

    Task {
      for await _ in Defaults.updates(.enabledPasteboardTypes) {
        statusItem.button?.appearsDisabled = isStatusItemDisabled
        updateStatusItemAccessibilityLabel()
      }
    }
  }

  @MainActor
  func applicationDidFinishLaunching(_ aNotification: Notification) {
    migrateUserDefaults()
    disableUnusedGlobalHotkeys()
    registerLaunchAtLoginIfNeeded()

    let memory = PopupMemoryController { await AppState.shared.history.clearSearchCache() }
    if !Self.isTesting { memory.startObserving() }
    panel = FloatingPanel(
      contentRect: NSRect(origin: .zero, size: Defaults[.windowSize]),
      identifier: Bundle.main.bundleIdentifier ?? "xyz.raszkiewicz.MaccyExtended",
      statusBarButton: statusItem.button,
      themedCornerRadius: { [integrationAppearance] in
        integrationAppearance.theme?.panel?.cornerRadius.map { CGFloat($0) }
      },
      onOpen: { [weak self] in
        memory.opened()
        guard !Self.isTesting else { return }
        self?.statusIconTask?.cancel()
        self?.integrationAppearance.startRefreshing(notifyOnFirstRead: true) { [weak self] in
          self?.panel?.updateCornerRadius()
          self?.applyPopupStatusIcon()
        }
      },
      onClose: { [integrationAppearance] in
        integrationAppearance.stopRefreshing()
        AppState.shared.history.cleanupImages()
        AppState.shared.popup.reset()
        memory.closed()
      }
    ) { [integrationAppearance] in
      ContentView(integrationAppearance: integrationAppearance)
    }

    UserAccessStore.shared.startAccessingStoredLocations()

    if MenuBarStudio.isAvailable && !Self.isTesting {
      Task {
        for await enabled in Defaults.updates(.publishApplet, initial: true) {
          if enabled {
            AppletPublisher.shared.start()
            AppletOutboxObserver.shared.start()
          } else {
            AppletOutboxObserver.shared.stop()
            AppletPublisher.shared.stop()
          }
        }
      }
    }

    if !Self.isTesting {
      statusIconTask = Task { [weak self] in
        let (style, pixels) = await Task.detached(priority: .utility) {
          let style = IntegrationTheme.readSelection().theme?.icons?.statusItem
          return (style, IntegrationIconPresentation.readPixels(Set(style?.icon?.asset.map { [$0] } ?? [])))
        }.value
        guard let self, !Task.isCancelled else { return }
        self.statusIconStyle = style
        self.statusIconPixels = pixels
        self.updateStatusItemIcon()
      }
    }

    if !Self.isTesting && !Defaults[.onboardingCompleted] {
      showOnboarding()
    }
  }

  /// Registers the app as a login item when the preference asks for it.
  ///
  /// Debug builds are skipped on purpose, so running the app from Xcode never
  /// replaces the installed app at the next login.
  private func registerLaunchAtLoginIfNeeded() {
    #if !DEBUG
      guard !Self.isTesting else { return }
      LaunchAtLogin.registerIfNeeded()
    #endif
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    panel?.focusForKeyboard()
    // Re-assert the preference after activation. This also restores the item
    // if macOS temporarily hid it while the app was still running.
    statusItem.isVisible = !Self.isUnitTesting && Defaults[.showInStatusBar]
  }

  @MainActor
  func showToast(_ message: String) {
    guard !Self.isUnitTesting else { return }
    toastDismissTask?.cancel()

    let panel = toastPanel ?? makeToastPanel()
    toastPanel = panel
    panel.contentView = NSHostingView(rootView: ToastView(message: message))
    panel.contentView?.layoutSubtreeIfNeeded()

    let size = panel.contentView?.fittingSize ?? NSSize(width: 120, height: 34)
    panel.setContentSize(size)

    let mouseLocation = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
      ?? NSScreen.main
    if let visibleFrame = screen?.visibleFrame {
      panel.setFrameOrigin(NSPoint(
        x: visibleFrame.midX - size.width / 2,
        y: visibleFrame.minY + 64
      ))
    }

    panel.orderFrontRegardless()
    toastDismissTask = Task { @MainActor [weak self, weak panel] in
      try? await Task.sleep(for: .milliseconds(1_500))
      guard !Task.isCancelled else { return }
      panel?.orderOut(nil)
      self?.toastDismissTask = nil
    }
  }

  @MainActor
  private func makeToastPanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 120, height: 34),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.ignoresMouseEvents = true
    return panel
  }

  private func showOnboarding() {
    onboardingWindowController = OnboardingWindowController { [weak self] in
      self?.finishOnboarding()
    }
    onboardingWindowController?.showWindow(nil)
    onboardingWindowController?.window?.center()
    onboardingWindowController?.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func finishOnboarding() {
    onboardingWindowController?.close()
    onboardingWindowController = nil
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    panel.toggle(height: AppState.shared.popup.height)
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    if MenuBarStudio.isAvailable && !Self.isTesting {
      AppletOutboxObserver.shared.stop()
      AppletPublisher.shared.stop()
    }
    if Defaults[.clearOnQuit] {
      AppState.shared.history.clear()
    }
  }

  @MainActor
  private func migrateUserDefaults() {
    let defaults = Defaults.Keys.preferencesSuite
    defaults.removeObject(forKey: "migrations")

    // Increase the Quick Search/Char Map default while preserving later manual resizing.
    let quickSearchWindowSizeMigrationKey = "quickSearchWindowSizeMigration"
    if defaults.integer(forKey: quickSearchWindowSizeMigrationKey) < 1 {
      if defaults.object(forKey: "quickSearchWindowSize") != nil,
         Defaults[.quickSearchWindowSize].height <= 480 {
        Defaults[.quickSearchWindowSize] = PopupPosition.spotlightSize()
      }
      defaults.set(1, forKey: quickSearchWindowSizeMigrationKey)
    }

    // Migrate the old inverse visibility keys only when they still exist.
    if defaults.object(forKey: "hideFooter") != nil {
      Defaults[.showFooter] = !defaults.bool(forKey: "hideFooter")
      defaults.removeObject(forKey: "hideFooter")
    }
    if defaults.object(forKey: "hideSearch") != nil {
      Defaults[.showSearch] = !defaults.bool(forKey: "hideSearch")
      defaults.removeObject(forKey: "hideSearch")
    }
    var types = Defaults[.enabledPasteboardTypes]
    if !types.isDisjoint(with: StorageType.images.types) {
      types.formUnion(StorageType.images.types)
    }
    types.insert(.webp)
    Defaults[.enabledPasteboardTypes] = types

    if Defaults[.size] == 200 {
      Defaults[.size] = HistorySizeLimits.defaultValue
    } else {
      Defaults[.size] = min(max(Defaults[.size], 1), HistorySizeLimits.maximum)
    }

    do {
      _ = try Storage.shared.cleanupOrphanedContents()
    } catch {
      Storage.shared.report(error)
    }
  }

  @MainActor
  @objc
  private func performStatusItemClick() {
    if let event = NSApp.currentEvent {
      let modifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

      if modifierFlags.contains(.option) {
        Defaults[.ignoreEvents].toggle()

        if modifierFlags.contains(.shift) {
          Defaults[.ignoreOnlyNextEvent] = Defaults[.ignoreEvents]
        }

        return
      }
    }

    panel.toggle(height: AppState.shared.popup.height, at: .statusItem)
  }

  @MainActor
  private func applyPopupStatusIcon() {
    statusIconStyle = integrationAppearance.theme?.icons?.statusItem
    statusIconPixels = [:]
    if let id = statusIconStyle?.icon?.asset {
      statusIconPixels[id] = integrationAppearance.iconPixels[id]
    }
    updateStatusItemIcon()
  }

  @MainActor
  private func updateStatusItemIcon() {
    let native = Defaults[.menuIcon].image
    guard let style = statusIconStyle else {
      statusItem.button?.contentTintColor = nil
      statusItem.button?.image = native
      return
    }
    let size = style.size.map { CGFloat($0) } ?? max(native.size.width, native.size.height)
    let replacement = IntegrationIconPresentation.replacement(for: style, size: size, pixels: statusIconPixels)
    let source = replacement ?? native
    let template = IntegrationIconPresentation.usesTemplate(source, style: style)
    if replacement != nil || style.size != nil || source.isTemplate != template,
       let image = source.copy() as? NSImage {
      let nativeSide = max(image.size.width, image.size.height)
      if nativeSide > 0, style.size != nil {
        image.size = CGSize(width: image.size.width * size / nativeSide, height: image.size.height * size / nativeSide)
      }
      image.isTemplate = template
      statusItem.button?.image = image
    } else {
      statusItem.button?.image = native
    }
    statusItem.button?.contentTintColor = style.tint.map {
      NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1)
    }
  }

  private func synchronizeMenuIconText() {
    _ = withObservationTracking {
      AppState.shared.menuIconText
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        if Defaults[.showRecentCopyInMenuBar] {
          self.statusItem.button?.title = AppState.shared.menuIconText
        }
        self.synchronizeMenuIconText()
      }
    }
  }

  private func disableUnusedGlobalHotkeys() {
    let names: [KeyboardShortcuts.Name] = [.delete, .pin, .togglePreview]
    KeyboardShortcuts.disable(names)

    NotificationCenter.default.addObserver(
      forName: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"),
      object: nil,
      queue: nil
    ) { notification in
      if let name = notification.userInfo?["name"] as? KeyboardShortcuts.Name, names.contains(name) {
        KeyboardShortcuts.disable(name)
      }
    }
  }
}

private struct ToastView: View {
  let message: String

  var body: some View {
    Text(message)
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(.primary)
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .background(.regularMaterial, in: Capsule())
      .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
      .fixedSize()
  }
}
