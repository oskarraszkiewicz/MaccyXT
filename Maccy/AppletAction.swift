import Defaults
import Foundation

/// Actions MaccyXT offers in its applet menu and performs when they come back
/// through the integration outbox. IDs are fixed wire values: Studio only
/// echoes them, so renaming one would break an older menu snapshot.
enum AppletAction: String, CaseIterable, Sendable {
  case openHistory = "open-history"
  case openQuickSearch = "open-quick-search"
  case openSettings = "open-settings"
}

enum MenuBarStudio {
  #if MENUBAR_STUDIO
  static let isAvailable = true
  #else
  static let isAvailable = false
  #endif

  // A preference saved by an opt-in build cannot enable another build.
  @MainActor static var isEnabled: Bool {
    isAvailable && !AppDelegate.isTesting && Defaults[.publishApplet]
  }

  static let sourcesChanged = Notification.Name("MaccyXT.AppletSourcesChanged")

  static func notifySourcesChanged() {
    guard isAvailable else { return }
    NotificationCenter.default.post(name: sourcesChanged, object: nil)
  }
}

/// Fixed wire names of MaccyXT's applet. Kept outside the main-actor classes
/// so file-format helpers can validate submissions without hopping actors.
enum AppletWire {
  static let appletID = "maccyxt"
  static let sourceID = AppletDocument.menuPrefix + appletID
  /// MenuBar Studio reads applets from its own host directory and writes
  /// responses to its own outbox, so MaccyXT publishes and listens there.
  static let hostDirectoryName = "MenuBar Studio"
  // Even an accidental reference to a singleton in a test must not reach
  // MenuBar Studio's real applet or outbox.
  @MainActor static let applicationSupport: URL = AppDelegate.isTesting
    ? FileManager.default.temporaryDirectory.appendingPathComponent("MaccyTests-\(UUID().uuidString)", isDirectory: true)
    : .applicationSupportDirectory
}
