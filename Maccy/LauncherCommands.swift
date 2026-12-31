import AppKit
import ApplicationServices
import Foundation
import Defaults
import KeyboardShortcuts
import Observation

enum BuiltInCommand: String, CaseIterable, Codable {
  case clearClipboard
  case lockScreen
  case sleep
  case startScreenSaver
  case scanner
  case screenshot
  case wirelessDiagnostics
  case printersAndScanners
  case windowLeftHalf
  case windowRightHalf
  case windowTopHalf
  case windowBottomHalf
  case windowMaximize
  case windowCenter
  case windowNextDisplay

  var title: String {
    String(localized: titleResource)
  }

  var searchTerms: [String] {
    // Keep full English command names searchable alongside the localized titles.
    let resource = titleResource
    return [String(localized: resource), resource.key, subtitle, keywords]
  }

  private var titleResource: LocalizedStringResource {
    switch self {
    case .clearClipboard: "Clear Clipboard"
    case .lockScreen: "Lock Screen"
    case .sleep: "Sleep"
    case .startScreenSaver: "Start Screen Saver"
    case .scanner: "Scanner"
    case .screenshot: "Screenshot and Screen Recording"
    case .wirelessDiagnostics: "Wireless Diagnostics"
    case .printersAndScanners: "Printers and Scanners"
    case .windowLeftHalf: "Window: Left Half"
    case .windowRightHalf: "Window: Right Half"
    case .windowTopHalf: "Window: Top Half"
    case .windowBottomHalf: "Window: Bottom Half"
    case .windowMaximize: "Window: Maximize"
    case .windowCenter: "Window: Center"
    case .windowNextDisplay: "Window: Next Display"
    }
  }

  var subtitle: String {
    switch self {
    case .clearClipboard: String(localized: "Clear the system clipboard without deleting MaccyXT history")
    case .lockScreen, .sleep, .startScreenSaver, .scanner, .screenshot,
         .wirelessDiagnostics, .printersAndScanners: String(localized: "System Command")
    default: String(localized: "Window Management")
    }
  }

  var icon: String {
    switch self {
    case .clearClipboard: "clipboard"
    case .lockScreen: "lock"
    case .sleep: "moon.zzz"
    case .startScreenSaver: "display"
    case .scanner: "scanner"
    case .screenshot: "camera.viewfinder"
    case .wirelessDiagnostics: "wifi"
    case .printersAndScanners: "printer"
    default: "macwindow"
    }
  }

  var keywords: String {
    switch self {
    case .clearClipboard: "clear empty clipboard schowek wyczyść"
    case .lockScreen: "lock screen blokada ekran"
    case .sleep: "sleep uśpij uspij system"
    case .startScreenSaver: "screen saver screensaver wygaszacz"
    case .scanner: "scanner scan skaner skanowanie image capture pobieranie obrazów"
    case .screenshot: "screenshot screen recording capture zrzut ekranu nagrywanie ekran"
    case .wirelessDiagnostics: "wireless diagnostics wifi wi-fi network diagnostyka sieci bezprzewodowej"
    case .printersAndScanners: "printers scanners printing drukarki skanery drukowanie"
    case .windowLeftHalf: "window left half okno lewo"
    case .windowRightHalf: "window right half okno prawo"
    case .windowTopHalf: "window top half okno góra"
    case .windowBottomHalf: "window bottom half okno dół"
    case .windowMaximize: "window maximize full okno maksymalizuj"
    case .windowCenter: "window center okno wyśrodkuj"
    case .windowNextDisplay: "window next monitor display ekran"
    }
  }

  // Explicit entry points only. Do not index background agents in CoreServices.
  var systemUtilityURL: URL? {
    switch self {
    case .scanner: URL(fileURLWithPath: "/System/Applications/Image Capture.app")
    case .screenshot: URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")
    case .wirelessDiagnostics:
      URL(fileURLWithPath: "/System/Library/CoreServices/Applications/Wireless Diagnostics.app")
    case .printersAndScanners:
      URL(string: "x-apple.systempreferences:com.apple.preference.printfax")
    default: nil
    }
  }

  @MainActor
  func perform() {
    if let url = systemUtilityURL {
      AppState.shared.popup.close()
      NSWorkspace.shared.open(url)
      return
    }
    switch self {
    case .clearClipboard:
      let cleared = Clipboard.shared.clearCurrentContents()
      AppState.shared.popup.close()
      AppState.shared.appDelegate?.showToast(
        cleared ? String(localized: "Cleared clipboard") : String(localized: "Could not clear clipboard")
      )
    case .lockScreen:
      AppState.shared.popup.close()
      ProcessRunner.run(
        executable: URL(fileURLWithPath: "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"),
        arguments: ["-suspend"]
      )
    case .sleep:
      AppState.shared.popup.close()
      ProcessRunner.run(
        executable: URL(fileURLWithPath: "/usr/bin/osascript"),
        arguments: ["-e", "tell application \"System Events\" to sleep"]
      )
    case .startScreenSaver:
      AppState.shared.popup.close()
      NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
    default:
      let application = AppState.shared.insertionTargetApplication
      AppState.shared.popup.close()
      WindowManager.perform(self, application: application)
    }
  }
}

enum CommandPins {
  private static let key = "quickSearch.pinnedCommands"

  static func contains(_ identifier: String) -> Bool {
    identifiers.contains(identifier)
  }

  static func toggle(_ identifier: String) {
    var values = identifiers
    if !values.insert(identifier).inserted { values.remove(identifier) }
    Defaults.Keys.preferencesSuite.set(Array(values), forKey: key)
  }

  static var identifiers: Set<String> {
    Set(Defaults.Keys.preferencesSuite.stringArray(forKey: key) ?? [])
  }
}

struct ScriptCommand: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var executable: String
  var arguments: [String] = []
  var alias = ""
  var keywords: [String] = []
  var isPinned = false
  var hasShortcut = false
  var isTextTransformer = false

  var displayTitle: String { alias.isEmpty ? name : alias }

  var shortcutName: KeyboardShortcuts.Name {
    KeyboardShortcuts.Name("quickSearch.script.\(id.uuidString)")
  }

  mutating func updateArguments(fromEditorText text: String) {
    // The line-based editor cannot represent every valid argv unambiguously.
    // Editing other properties must retain existing empty/multiline arguments.
    guard text != arguments.joined(separator: "\n") else { return }
    arguments = text.split(whereSeparator: \.isNewline).map(String.init)
  }

  func matches(_ query: String) -> Bool {
    let searchable = ([name, alias, executable] + keywords).joined(separator: " ")
    return query.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy {
      searchable.localizedCaseInsensitiveContains($0)
    }
  }
}

extension ScriptCommand {
  private enum CodingKeys: String, CodingKey {
    case id, name, executable, arguments, alias, keywords, isPinned, hasShortcut, isTextTransformer
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(UUID.self, forKey: .id)
    name = try values.decode(String.self, forKey: .name)
    executable = try values.decode(String.self, forKey: .executable)
    arguments = try values.decodeIfPresent([String].self, forKey: .arguments) ?? []
    alias = try values.decodeIfPresent(String.self, forKey: .alias) ?? ""
    keywords = try values.decodeIfPresent([String].self, forKey: .keywords) ?? []
    isPinned = try values.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    hasShortcut = try values.decodeIfPresent(Bool.self, forKey: .hasShortcut) ?? false
    isTextTransformer = try values.decodeIfPresent(Bool.self, forKey: .isTextTransformer) ?? false
  }
}

@Observable
final class ScriptCommandStore {
  static let shared = ScriptCommandStore()
  private(set) var commands: [ScriptCommand]
  private let defaults: UserDefaults
  private let key = "quickSearch.scriptCommands"

  init(defaults: UserDefaults = Defaults.Keys.preferencesSuite) {
    self.defaults = defaults
    commands = defaults.decodeJSON([ScriptCommand].self, forKey: key) ?? []
  }

  func save(_ command: ScriptCommand) {
    var command = command
    command.name = command.name.trimmingCharacters(in: .whitespacesAndNewlines)
    command.executable = command.executable.trimmingCharacters(in: .whitespacesAndNewlines)
    command.alias = command.alias.trimmingCharacters(in: .whitespacesAndNewlines)
    command.keywords = command.keywords.filter { !$0.isEmpty }
    if let index = commands.firstIndex(where: { $0.id == command.id }) {
      commands[index] = command
    } else {
      commands.append(command)
    }
    persist()
  }

  func delete(ids: Set<UUID>) {
    commands.removeAll { ids.contains($0.id) }
    persist()
  }

  func command(id: UUID) -> ScriptCommand? { commands.first { $0.id == id } }

  @discardableResult
  func togglePin(id: UUID) -> Bool {
    guard let index = commands.firstIndex(where: { $0.id == id }) else { return false }
    commands[index].isPinned.toggle()
    persist()
    return commands[index].isPinned
  }

  private func persist() {
    defaults.setJSON(commands, forKey: key)
    MenuBarStudio.notifySourcesChanged()
  }
}

@Observable
final class AppleShortcutsStore {
  static let shared = AppleShortcutsStore()
  private(set) var names: [String] = []
  private var loaded = false
  private var lastLoad: ContinuousClock.Instant?
  private var isLoading = false
  private let loader: (@escaping (Result<String, Error>) -> Void) -> Void

  init(loader: @escaping (@escaping (Result<String, Error>) -> Void) -> Void = { completion in
    if AppDelegate.isTesting {
      completion(.success(""))
      return
    }
    ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/shortcuts"), arguments: ["list"],
                      completion: completion)
  }) {
    self.loader = loader
  }

  func refreshOnOpen() {
    if let lastLoad, ContinuousClock.now - lastLoad < .seconds(30) { return }
    loadIfNeeded(force: true)
  }

  func loadIfNeeded(force: Bool = false) {
    guard !isLoading, force || !loaded else { return }
    isLoading = true
    loader { [weak self] result in
      guard let self else { return }
      self.isLoading = false
      guard case .success(let output) = result else { return }
      self.loaded = true
      self.lastLoad = .now
      self.names = output.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
      Task { @MainActor in
        AppState.shared.quickSearch.appleShortcutsDidChange()
        MenuBarStudio.notifySourcesChanged()
      }
    }
  }

  func run(_ name: String) {
    ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/shortcuts"), arguments: ["run", name])
  }
}

private enum WindowManager {
  @MainActor
  static func perform(_ command: BuiltInCommand, application: NSRunningApplication?) {
    guard Accessibility.check() || Accessibility.requestPostEventAccess(),
          let application else { return }
    let app = AXUIElementCreateApplication(application.processIdentifier)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
          let window = value else { return }
    let element = window as! AXUIElement
    guard let currentScreen = screen(for: element) ?? NSScreen.main else { return }
    let visible = currentScreen.visibleFrame
    var frame = visible

    switch command {
    case .windowLeftHalf: frame.size.width /= 2
    case .windowRightHalf:
      frame.size.width /= 2
      frame.origin.x += frame.width
    case .windowTopHalf:
      frame.size.height /= 2
      frame.origin.y += frame.height
    case .windowBottomHalf: frame.size.height /= 2
    case .windowCenter:
      frame.size = CGSize(width: visible.width * 0.72, height: visible.height * 0.78)
      frame.origin.x = visible.midX - frame.width / 2
      frame.origin.y = visible.midY - frame.height / 2
    case .windowNextDisplay:
      guard let index = NSScreen.screens.firstIndex(of: currentScreen), NSScreen.screens.count > 1 else { return }
      frame = NSScreen.screens[(index + 1) % NSScreen.screens.count].visibleFrame
    default: break
    }
    set(frame: frame, for: element)
  }

  private static func screen(for window: AXUIElement) -> NSScreen? {
    guard let frame = frame(of: window) else { return nil }
    return NSScreen.screens.max { first, second in
      first.frame.intersection(frame).area < second.frame.intersection(frame).area
    }
  }

  private static func frame(of window: AXUIElement) -> CGRect? {
    var positionValue: CFTypeRef?
    var sizeValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
          AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success else { return nil }
    var position = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
          AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
    let referenceY = NSScreen.screens.first?.frame.maxY ?? 0
    return CGRect(
      x: position.x,
      y: referenceY - position.y - size.height,
      width: size.width,
      height: size.height
    )
  }

  private static func set(frame: CGRect, for window: AXUIElement) {
    let referenceY = NSScreen.screens.first?.frame.maxY ?? 0
    var position = CGPoint(x: frame.minX, y: referenceY - frame.maxY)
    var size = frame.size
    if let value = AXValueCreate(.cgPoint, &position) {
      AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }
    if let value = AXValueCreate(.cgSize, &size) {
      AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }
  }
}

private extension CGRect {
  var area: CGFloat { max(width, 0) * max(height, 0) }
}
