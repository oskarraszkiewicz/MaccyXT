import AppKit
import Defaults
import Foundation
import SwiftUI

@Observable
class AppState {
  static let shared = AppState(history: History.shared, footer: Footer())

  let multiSelectionEnabled = false

  var appDelegate: AppDelegate?
  var popup: Popup
  var history: History
  var quickSearch = QuickSearch()
  var quickSearchOnlyMode = false
  var characterPickerMode = false
  var characterPickerTargetApplication: NSRunningApplication?
  var emojiInputSetupPresented = false
  var colorPickerMode = false
  var colorPickerInitialColor: ColorValue?

  var insertionTargetApplication: NSRunningApplication? {
    let frontmost = NSWorkspace.shared.frontmostApplication
    if appDelegate?.panel?.isPresented == true
      || frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
      return appDelegate?.panel?.targetApplication
    }
    return frontmost
  }
  var footer: Footer
  var navigator: NavigationManager
  var preview: SlideoutController

  var searchVisible: Bool {
    if quickSearchOnlyMode { return true }
    if !Defaults[.showSearch] { return false }
    switch Defaults[.searchVisibility] {
    case .always: return true
    case .duringSearch: return !history.searchQuery.isEmpty
    }
  }

  var menuIconText: String {
    var title = history.firstUnpinnedItem?.text.shortened(to: 100)
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    title.unicodeScalars.removeAll(where: CharacterSet.newlines.contains)
    return title.shortened(to: 20)
  }

  private let about = About()
  @ObservationIgnored private var preferencesController: PreferencesWindow?
  @ObservationIgnored private var preferencesWindow: NSWindow?
  private var quickSearchConfigurationWindowController: QuickSearchConfigurationWindowController?
  private var snippetInsertionWindowController: SnippetInsertionWindowController?
  @ObservationIgnored fileprivate var colorSamplerSession: ColorSamplerSession?
  private var dynamicLinkWindowController: DynamicLinkWindowController?
  private var snippetPreparationTask: Task<Void, Never>?
  @ObservationIgnored private var scriptConsoleControllers = [UUID: ScriptConsoleWindowController]()
  @ObservationIgnored private var textTransformationTask: Task<Void, Never>?
  var isTransformingText = false

  @MainActor
  func transformText(_ source: HistoryItem, using command: ScriptCommand) {
    guard !isTransformingText else { return }
    isTransformingText = true
    textTransformationTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        self.isTransformingText = false
        self.textTransformationTask = nil
      }
      do {
        _ = try await TextTransformer.apply(command, to: source, in: self.history)
        self.appDelegate?.showToast(String(localized: "Transformed text added to history."))
      } catch is CancellationError {
        // A canceled transformation never adds a partial result.
      } catch {
        self.appDelegate?.showToast(error.localizedDescription)
      }
    }
  }

  func cancelTextTransformation() { textTransformationTask?.cancel() }

  @MainActor
  @discardableResult
  func openScriptConsole(_ command: ScriptCommand) -> ScriptConsoleWindowController {
    cancelSnippetPreparation()
    popup.close()
    let id = UUID()
    // Preserve the existing limit until a different interactive policy is chosen.
    let session = ScriptConsoleSession(command: command, timeout: 30)
    let controller = ScriptConsoleWindowController(session: session) { [weak self] in
      self?.scriptConsoleControllers[id] = nil
    }
    scriptConsoleControllers[id] = controller
    session.start()
    controller.showWindow(nil)
    controller.window?.center()
    controller.window?.makeKeyAndOrderFront(nil)
    if !AppDelegate.isTesting { NSApp.activate(ignoringOtherApps: true) }
    return controller
  }

  func cancelSnippetPreparation() {
    snippetPreparationTask?.cancel()
    snippetPreparationTask = nil
    Clipboard.shared.cancelSnippetPaste()
  }

  init(history: History, footer: Footer) {
    self.history = history
    self.footer = footer
    popup = Popup()
    navigator = NavigationManager(history: history, footer: footer)
    preview = SlideoutController(
      onContentResize: { contentWidth in
        Defaults[.windowSize].width = contentWidth
      },
      onSlideoutResize: { previewWidth in
        Defaults[.previewWidth] = previewWidth
      })
    preview.contentWidth = Defaults[.windowSize].width
    preview.slideoutWidth = Defaults[.previewWidth]
  }

  @MainActor
  func select(flags modifierFlags: NSEvent.ModifierFlags) {
    if !navigator.selection.isEmpty {
      if navigator.isMultiSelectInProgress {
        navigator.isManualMultiSelect = false
        history.startPasteStack(selection: &navigator.selection, flags: modifierFlags)
      } else {
        history.select(navigator.selection.first, flags: modifierFlags)
      }
    } else if let quickResult = quickSearch.selectedResult {
      quickSearch.select(quickResult, recording: history.searchQuery)
      history.searchQuery = ""
    } else if let item = footer.selectedItem {
      if item.confirmation != nil, Defaults[.suppressClearAlert] == false {
        item.showConfirmation = true
      } else {
        item.action()
      }
    } else if !history.searchQuery.isEmpty {
      Clipboard.shared.copyInMaccy(history.searchQuery)
      history.searchQuery = ""
    }
  }

  @MainActor
  func togglePin() {
    withTransaction(Transaction()) {
      navigator.selection.forEach { _, item in
        history.togglePin(item)
      }
    }
  }

  @MainActor
  func removePasteStack() {
    history.interruptPasteStack()
    navigator.highlightFirst()
  }

  @MainActor
  func deleteSelection() {
    guard let leadItem = navigator.leadHistoryItem else { return }
    let nextUnselectedItem = history.visibleItems.nearest(to: leadItem) { !$0.isSelected }

    withTransaction(Transaction()) {
      navigator.selection.forEach { _, item in
        history.delete(item)
      }
      navigator.select(item: nextUnselectedItem)
    }
  }

  func openAbout() {
    about.openAbout(nil)
  }

  @MainActor
  func openQuickSearchConfiguration(for result: QuickSearchResult) {
    guard result.configurationIdentifier != nil else { return }

    popup.close()
    quickSearchConfigurationWindowController?.close()
    quickSearchConfigurationWindowController = QuickSearchConfigurationWindowController(
      result: result
    ) { [weak self] in
      self?.quickSearchConfigurationWindowController = nil
    }
    quickSearchConfigurationWindowController?.showWindow(nil)
    quickSearchConfigurationWindowController?.window?.center()
    quickSearchConfigurationWindowController?.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @MainActor
  func pickColorFromScreen() {
    popup.close()
    let session = ColorSamplerSession()
    colorSamplerSession = session
    session.start { color in
      let selectedColor = color?.usingColorSpace(.sRGB).map {
        ColorValue(
          red: Double($0.redComponent),
          green: Double($0.greenComponent),
          blue: Double($0.blueComponent)
        )
      }
      Task { @MainActor in
        AppState.shared.colorSamplerSession = nil
        guard let selectedColor else { return }
        AppState.shared.popup.showColorPicker(color: selectedColor)
      }
    }
  }

  @MainActor
  func openSnippet(id: UUID) {
    cancelSnippetPreparation()
    guard let snippet = SnippetStore.shared.snippet(id: id) else { return }

    let template = SnippetTemplate(snippet.content)
    let clipboard = Clipboard.shared.string
    let targetApplication = insertionTargetApplication
    popup.close()
    history.searchQuery = ""

    snippetPreparationTask = Task { [weak self] in
      do {
        let outputs = try await SnippetScriptResolver.outputs(
          for: template, commands: ScriptCommandStore.shared.commands
        )
        try Task.checkCancellation()
        self?.presentSnippet(
          snippet,
          template: template,
          clipboard: clipboard,
          scriptOutputs: outputs,
          targetApplication: targetApplication
        )
      } catch is CancellationError {
        return
      } catch {
        self?.appDelegate?.showToast(error.localizedDescription)
      }
    }
  }

  @MainActor
  private func presentSnippet(
    _ snippet: Snippet,
    template: SnippetTemplate,
    clipboard: String,
    scriptOutputs: [String: String],
    targetApplication: NSRunningApplication?
  ) {
    if template.fields.isEmpty {
      Clipboard.shared.pasteText(template.render(
        values: [:],
        clipboard: clipboard,
        scriptOutputs: scriptOutputs
      ), targetApplication: targetApplication)
      return
    }

    snippetInsertionWindowController?.close()
    snippetInsertionWindowController = SnippetInsertionWindowController(
      snippet: snippet,
      clipboard: clipboard,
      scriptOutputs: scriptOutputs,
      targetApplication: targetApplication
    ) { [weak self] in
      self?.snippetInsertionWindowController = nil
    }
    snippetInsertionWindowController?.showWindow(nil)
    snippetInsertionWindowController?.window?.center()
    snippetInsertionWindowController?.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @MainActor
  @discardableResult
  func openDynamicURL(_ url: URL) -> Bool {
    guard !url.isFileURL,
          let source = url.absoluteString.removingPercentEncoding else { return false }
    let template = SnippetTemplate(source)
    guard template.isDynamic else { return false }

    cancelSnippetPreparation()
    popup.close()
    history.searchQuery = ""
    let clipboard = Clipboard.shared.string
    snippetPreparationTask = Task { [weak self] in
      do {
        let outputs = try await SnippetScriptResolver.outputs(
          for: template, commands: ScriptCommandStore.shared.commands
        )
        try Task.checkCancellation()
        self?.presentDynamicLink(url, template: template, clipboard: clipboard, scriptOutputs: outputs)
      } catch is CancellationError {
        return
      } catch {
        self?.appDelegate?.showToast(error.localizedDescription)
      }
    }
    return true
  }

  @MainActor
  private func presentDynamicLink(
    _ url: URL, template: SnippetTemplate, clipboard: String, scriptOutputs: [String: String]
  ) {
    if template.fields.isEmpty,
       let renderedURL = URL(string: template.render(values: [:], clipboard: clipboard, scriptOutputs: scriptOutputs)) {
      NSWorkspace.shared.open(renderedURL)
      return
    }
    dynamicLinkWindowController?.close()
    dynamicLinkWindowController = DynamicLinkWindowController(
      title: QuickSearchConfigurationStore.shared.displayTitle(for: url),
      template: template,
      clipboard: clipboard,
      scriptOutputs: scriptOutputs
    ) { [weak self] in
      self?.dynamicLinkWindowController = nil
    }
    dynamicLinkWindowController?.showWindow(nil)
    dynamicLinkWindowController?.window?.center()
    dynamicLinkWindowController?.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @MainActor
  func openEmojiInputSetup() {
    if let panel = appDelegate?.panel, panel.isPresented { panel.close(restoringTarget: false) }
    emojiInputSetupPresented = true
    openPreferences(pane: .general)
  }

  @MainActor
  func openPreferences(pane: PreferencesPaneIdentifier? = nil) {
    if preferencesController == nil {
      let panes = MaccyPreferencesView.panes
      let controller = PreferencesWindow(identifier: "MaccyXT.Preferences", appName: "MaccyXT", panes: panes)
      let width = PreferencesWindow.preferredWidth(titles: panes.map(\.title), minimum: 720)
      let content = MaccyPreferencesView(controller: controller)
        .environment(self)
      preferencesWindow = controller.makeWindow(
        content,
        minimumSize: MaccyPreferencesView.minimumSize,
        preferredSize: CGSize(width: width, height: 600)
      )
      preferencesController = controller
    }
    preferencesController?.show(pane: pane)
  }

  func quit() {
    NSApp.terminate(self)
  }
}

private struct MaccyPreferencesView: View {
  @Environment(AppState.self) private var state
  static let minimumSize = CGSize(width: 560, height: 390)
  let controller: PreferencesWindow

  static var panes: [PreferencesWindow.Pane] {
    [
      pane(.general, NSLocalizedString("Title", tableName: "GeneralSettings", comment: ""), "gearshape"),
      pane(.storage, NSLocalizedString("Title", tableName: "StorageSettings", comment: ""), "externaldrive"),
      pane(.appearance, NSLocalizedString("Title", tableName: "AppearanceSettings", comment: ""), "paintpalette"),
      pane(.pins, NSLocalizedString("Title", tableName: "PinsSettings", comment: ""), "pin.circle"),
      pane(.quickSearch, String(localized: "Quick Search"), "magnifyingglass"),
      pane(.snippets, String(localized: "Snippets"), "text.quote"),
      pane(.scriptCommands, String(localized: "Scripts"), "terminal"),
      pane(.ignore, NSLocalizedString("Title", tableName: "IgnoreSettings", comment: ""), "nosign"),
      pane(.advanced, NSLocalizedString("Title", tableName: "AdvancedSettings", comment: ""), "gearshape.2")
    ]
  }

  var body: some View {
    @Bindable var state = state
    GeometryReader { geometry in
      PreferencesPaneStack(window: controller, content: paneContent)
        // AppKit can propose zero before the hosting window has been sized.
        .environment(\.preferencesWidth, max(Self.minimumSize.width, geometry.size.width))
        .environment(\.preferencesHeight, max(Self.minimumSize.height, geometry.size.height))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
    .sheet(isPresented: $state.emojiInputSetupPresented) { EmojiInputSetup() }
  }

  @ViewBuilder
  private func paneContent(_ id: PreferencesPaneIdentifier) -> some View {
    switch id {
    case .general:
      GeneralSettingsPane()
    case .storage:
      ScrollView {
        StorageSettingsPane().frame(maxWidth: .infinity)
      }
    case .appearance:
      AppearanceSettingsPane()
    case .pins:
      PinsSettingsPane().modelContainer(Storage.shared.container)
    case .quickSearch:
      QuickSearchItemsSettingsPane()
    case .snippets:
      SnippetsSettingsPane()
    case .scriptCommands:
      ScriptCommandsSettingsPane()
    case .ignore:
      IgnoreSettingsPane()
    case .advanced:
      AdvancedSettingsPane()
    default:
      EmptyView()
    }
  }

  private static func pane(
    _ id: PreferencesPaneIdentifier, _ title: String, _ symbol: String
  ) -> PreferencesWindow.Pane {
    PreferencesWindow.Pane(
      id: id,
      title: title,
      subtitle: title,
      image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    )
  }
}

@MainActor
fileprivate final class ColorSamplerSession {
  private let sampler = NSColorSampler()
  private var localKeyMonitor: Any?
  private var globalKeyMonitor: Any?
  private var lastEventTimestamp: TimeInterval = -.infinity

  func start(completion: @escaping (NSColor?) -> Void) {
    if !CGPreflightListenEventAccess() {
      CGRequestListenEventAccess()
    }
    localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      self?.handle(event) ?? event
    }
    globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
      let keyCode = event.keyCode
      let modifiers = event.modifierFlags.rawValue
      let timestamp = event.timestamp
      Task { @MainActor in
        AppState.shared.colorSamplerSession?.moveCursor(
          keyCode: keyCode,
          modifiers: NSEvent.ModifierFlags(rawValue: modifiers),
          timestamp: timestamp
        )
      }
    }
    sampler.show { [weak self] color in
      MainActor.assumeIsolated {
        self?.stopMonitoring()
        completion(color)
      }
    }
  }

  private func handle(_ event: NSEvent) -> NSEvent? {
    let handled = moveCursor(
      keyCode: event.keyCode,
      modifiers: event.modifierFlags,
      timestamp: event.timestamp
    )
    return handled ? nil : event
  }

  @discardableResult
  fileprivate func moveCursor(
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags,
    timestamp: TimeInterval
  ) -> Bool {
    guard timestamp != lastEventTimestamp else { return true }
    lastEventTimestamp = timestamp
    let distance: CGFloat = modifiers.contains(.shift) ? 10 : 1
    let offset: CGPoint
    switch keyCode {
    case 123: offset = CGPoint(x: -distance, y: 0)
    case 124: offset = CGPoint(x: distance, y: 0)
    case 125: offset = CGPoint(x: 0, y: distance)
    case 126: offset = CGPoint(x: 0, y: -distance)
    default: return false
    }

    guard let location = CGEvent(source: nil)?.location else { return false }
    CGWarpMouseCursorPosition(CGPoint(x: location.x + offset.x, y: location.y + offset.y))
    return true
  }

  private func stopMonitoring() {
    if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
    if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
    localKeyMonitor = nil
    globalKeyMonitor = nil
  }

  deinit {
    if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
    if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
  }
}
