import AppKit

struct Accessibility {
  static var isPostEventAllowed: Bool { CGPreflightPostEventAccess() }

  @discardableResult
  static func requestPostEventAccess() -> Bool {
    CGRequestPostEventAccess()
  }

  static func openSettings() {
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
      return
    }

    NSWorkspace.shared.open(url)
  }

  static func check() -> Bool {
    guard isPostEventAllowed else {
      return false
    }

    return true
  }
}
