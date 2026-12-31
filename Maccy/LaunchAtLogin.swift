import Defaults
import OSLog
import ServiceManagement

/// Manages the "Launch at login" login item.
///
/// The stored preference is the source of truth and defaults to enabled, so the
/// app registers itself as a login item on the first launch. Turning the
/// toggle off in the settings removes the login item and keeps it removed on
/// the following launches.
enum LaunchAtLogin {
  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "xyz.raszkiewicz.MaccyExtended",
    category: "LaunchAtLogin"
  )

  /// Whether the app is currently registered as a login item.
  ///
  /// A login item that still waits for the user's approval in System Settings
  /// counts as registered.
  static var isRegistered: Bool {
    isRegistered(status: SMAppService.mainApp.status)
  }

  static func isRegistered(status: SMAppService.Status) -> Bool {
    LoginItemSupport.isRegistered(status)
  }

  /// Whether the login item still has to be registered to match the preference.
  static func shouldRegister(desired: Bool, status: SMAppService.Status) -> Bool {
    if case .register? = LoginItemSupport.mutation(desired: desired, status: status) { return true }
    return false
  }

  /// Registers the login item when the stored preference asks for it.
  ///
  /// The login item is never removed here, only the user can turn it off.
  ///
  /// - Returns: `nil` on success, otherwise the error that prevented the change.
  @discardableResult
  static func registerIfNeeded() -> Error? {
    guard Defaults[.launchAtLogin] else { return nil }
    return apply(desired: true)
  }

  /// Matches the system login item state with the wanted state.
  ///
  /// - Returns: `nil` on success, otherwise the error that prevented the change.
  @discardableResult
  static func apply(desired: Bool) -> Error? {
    let service = SMAppService.mainApp
    do {
      switch LoginItemSupport.mutation(desired: desired, status: service.status) {
      case .register:
        try service.register()
      case .unregister:
        try service.unregister()
      case nil:
        break
      }
    } catch {
      logger.error("Could not update the login item: \(error.localizedDescription)")
      return error
    }
    return nil
  }
}
