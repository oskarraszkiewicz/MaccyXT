import AppKit
import Carbon
import Security
import SwiftUI

enum EmojiInputSource {
  private static let sourceID = "org.maccyxt.EmojiInput"
  private static let legacyID = "org.maccyxt.EmojiPaletteProbe"
  private static let helperName = "MaccyXT Emoji Input.app"
  private static var installationFolder: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Input Methods", isDirectory: true)
  }
  static let requirement = signingRequirement(for: sourceID)

  private static func signingRequirement(for identifier: String) -> SecRequirement? {
    let rule = "anchor apple generic and identifier \"\(identifier)\""
      + " and certificate leaf[subject.OU] = \"JRKN97YM52\""
    var requirement: SecRequirement?
    let status = SecRequirementCreateWithString(rule as CFString, [], &requirement)
    return status == errSecSuccess ? requirement : nil
  }

  static var isBundled: Bool { FileManager.default.fileExists(atPath: bundledHelper.path) }

  private static var bundledHelper: URL {
    Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(helperName)", isDirectory: true)
  }

  @MainActor
  static func find(includeDisabled: Bool = false) -> TISInputSource? {
    let filter = [
      kTISPropertyInputSourceID as String: sourceID,
      kTISPropertyBundleID as String: sourceID,
      kTISPropertyInputSourceCategory as String: kTISCategoryPaletteInputSource as String
    ]
    guard let list = TISCreateInputSourceList(filter as CFDictionary, includeDisabled)?.takeRetainedValue(),
          CFArrayGetCount(list) == 1, let raw = CFArrayGetValueAtIndex(list, 0) else { return nil }
    let source = Unmanaged<TISInputSource>.fromOpaque(raw).takeUnretainedValue()
    guard isTrue(source, kTISPropertyInputSourceIsSelectCapable),
          includeDisabled || isTrue(source, kTISPropertyInputSourceIsEnabled) else { return nil }
    return source
  }

  static func isTrue(_ source: TISInputSource, _ key: CFString) -> Bool {
    guard let value = TISGetInputSourceProperty(source, key) else { return false }
    return Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue() == kCFBooleanTrue
  }

  @MainActor private static var setupTask: Task<Void, Error>?
  @MainActor private static var verifiedHelper: NSRunningApplication?

  @MainActor
  static func setUp() async throws {
    if let setupTask { return try await setupTask.value }
    let task = Task { @MainActor in try await installAndEnable() }
    setupTask = task
    defer { setupTask = nil }
    try await task.value
  }

  @MainActor
  private static func installAndEnable() async throws {
    let folder = installationFolder
    let installation = try await Task.detached(priority: .userInitiated) {
      try installHelper(from: bundledHelper, into: folder)
    }.value
    try await retireHelperIfNeeded(installation)
    // macOS may invalidate the old registration after the replacement is visible.
    // Reacquire the source each time; never reuse an invalidated TIS handle.
    for attempt in 0..<3 {
      try Task.checkCancellation()
      if (attempt == 0 && installation.replacedExisting) || find(includeDisabled: true) == nil {
        guard TISRegisterInputSource(installation.url as CFURL) == noErr else { throw SetupError.registration }
      }
      var requested = false
      for _ in 0..<15 {
        if find() != nil {
          let app = try await launchHelper()
          if installation.replacedExisting || requested {
            try await Task.sleep(for: .milliseconds(350))
          }
          if !app.isTerminated, find() != nil {
            verifiedHelper = app
            return
          }
          break
        }
        if !requested, let source = find(includeDisabled: true),
           isTrue(source, kTISPropertyInputSourceIsEnableCapable) {
          requested = true
          _ = TISEnableInputSource(source)
        }
        try await Task.sleep(for: .milliseconds(100))
      }
    }
    throw find(includeDisabled: true) == nil ? SetupError.registration : SetupError.activation
  }

  @MainActor
  static func ensureRunning() async throws {
    if let setupTask { return try await setupTask.value }
    if let verifiedHelper, !verifiedHelper.isTerminated,
       isValidGuest(verifiedHelper.processIdentifier) { return }
    // A previous release can still be enabled and signed by the same team.
    // Check the installed version before trusting a newly encountered process.
    guard find() != nil, FileManager.default.fileExists(
      atPath: installationFolder.appendingPathComponent(helperName).path
    ) else { throw SetupError.activation }
    try await setUp()
  }

  @MainActor
  private static func launchHelper() async throws -> NSRunningApplication {
    let url = installationFolder.appendingPathComponent(helperName, isDirectory: true)
    let app: NSRunningApplication
    if let running = NSRunningApplication.runningApplications(withBundleIdentifier: sourceID)
      .first(where: { !$0.isTerminated && matchesInstallation($0, at: url) }) {
      app = running
    } else {
      try await Task.detached(priority: .userInitiated) {
        _ = try validatedVersion(of: url)
      }.value
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = false
      app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
    let deadline = ContinuousClock.now + .seconds(3)
    while !app.isFinishedLaunching && !app.isTerminated && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    guard app.isFinishedLaunching, !app.isTerminated, matchesInstallation(app, at: url),
          isValidGuest(app.processIdentifier) else { throw SetupError.restart }
    return app
  }

  // Gatekeeper can mount the installed helper at a randomized, read-only URL.
  // Compare the running code's signed identity with the verified installation.
  private static func matchesInstallation(_ app: NSRunningApplication, at url: URL) -> Bool {
    guard let running = app.bundleURL else { return false }
    if running.path == url.path { return true }
    guard running.pathComponents.contains("AppTranslocation"),
          app.bundleIdentifier == sourceID else { return false }
    var installed: SecStaticCode?
    var guest: SecCode?
    var live: SecStaticCode?
    let attributes = [kSecGuestAttributePid as String: app.processIdentifier] as CFDictionary
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &installed) == errSecSuccess, let installed,
          SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest,
          SecCodeCopyStaticCode(guest, [], &live) == errSecSuccess, let live,
          let hash = codeHash(installed) else { return false }
    return codeHash(live) == hash
  }

  private static func codeHash(_ code: SecStaticCode) -> Data? {
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess else { return nil }
    return (info as NSDictionary?)?[kSecCodeInfoUnique] as? Data
  }

  struct Installation {
    let url: URL
    let replacedExisting: Bool

    func shouldRetire(runningAt bundleURL: URL, validGuest: @autoclosure () -> Bool) -> Bool {
      guard bundleURL.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path else { return false }
      return replacedExisting || !validGuest()
    }
  }

  static func installHelper(from bundled: URL, into folder: URL) throws -> Installation {
    let files = FileManager.default
    let version = try validatedVersion(of: bundled)
    let destination = folder.appendingPathComponent(helperName, isDirectory: true)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let existing = files.fileExists(atPath: destination.path)
    if existing {
      do {
        let installed = try validatedVersion(of: destination)
        if installed.compare(version, options: .numeric) != .orderedAscending {
          return Installation(url: destination, replacedExisting: false)
        }
      } catch SetupError.invalidHelper {
        // Only a signed predecessor at the installation path may be migrated.
        // Never accept its identity for the bundled helper or a live connection.
        _ = try validatedVersion(of: destination, requirement: signingRequirement(for: legacyID))
      }
    }

    let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                appropriateFor: folder, create: true)
    defer { try? files.removeItem(at: staging) }
    let copy = staging.appendingPathComponent(helperName, isDirectory: true)
    try files.copyItem(at: bundled, to: copy)
    _ = try validatedVersion(of: copy)
    if existing {
      _ = try files.replaceItemAt(destination, withItemAt: copy)
    } else {
      try files.moveItem(at: copy, to: destination)
    }
    return Installation(url: destination, replacedExisting: existing)
  }

  @MainActor
  private static func retireHelperIfNeeded(_ installation: Installation) async throws {
    // Replacing a running bundle can leave the old executable mapped from
    // the replacement directory. Once that directory is removed, peer code
    // validation cannot resolve the old process even though it still runs.
    var candidates = NSRunningApplication.runningApplications(withBundleIdentifier: sourceID)
    if installation.replacedExisting {
      candidates += NSRunningApplication.runningApplications(withBundleIdentifier: legacyID)
    }
    let stale = candidates.filter { app in
      guard !app.isTerminated, let url = app.bundleURL else { return false }
      return installation.shouldRetire(runningAt: url, validGuest: isValidGuest(app.processIdentifier))
    }
    guard !stale.isEmpty else { return }
    for app in stale where !app.isTerminated { _ = app.terminate() }
    let deadline = ContinuousClock.now + .seconds(2)
    while stale.contains(where: { !$0.isTerminated }) {
      guard ContinuousClock.now < deadline else { throw SetupError.restart }
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  private static func isValidGuest(_ pid: pid_t) -> Bool {
    guard let requirement else { return false }
    var code: SecCode?
    let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
          let code else { return false }
    return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
  }

  private static func validatedVersion(of url: URL, requirement: SecRequirement? = EmojiInputSource.requirement) throws -> String {
    let attributes = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    var code: SecStaticCode?
    guard attributes.isDirectory == true, attributes.isSymbolicLink == false, let requirement,
          SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
          SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: UInt32(kSecCSStrictValidate)), requirement)
            == errSecSuccess else { throw SetupError.invalidHelper }
    // Read the sealed version rather than Foundation's cached Bundle metadata at this path.
    let info = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
    guard let metadata = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
          let version = metadata["CFBundleVersion"] as? String else { throw SetupError.invalidHelper }
    // Published builds restart at 1. Unmarked development builds sort before them.
    let generation = metadata["MaccyXTReleaseGeneration"] as? Int ?? 0
    return "\(generation).\(version)"
  }

  enum SetupError: Error {
    case invalidHelper, restart, registration, activation
  }
}

struct EmojiInputSetup: View {
  @Environment(\.dismiss) private var dismiss
  @State private var step = Step.start

  private enum Step {
    case start, installing, ready, failed
  }

  var body: some View {
    SettingsSheet(title: Text("Set Up Emoji Input"), width: 360) {
      switch step {
      case .start:
        Text("Enable direct emoji insertion without using the clipboard.")
      case .installing:
        ProgressView("Setting up Emoji Input…")
      case .ready:
        Label("Emoji Input is ready.", systemImage: "checkmark.circle.fill")
      case .failed:
        Text("macOS couldn’t enable Emoji Input. Try again.")
      }
    } footer: {
      if step == .ready {
        DialogActions(primary: "Done") { dismiss() }
      } else {
        DialogActions(primary: step == .failed ? "Retry" : "Enable", onCancel: { dismiss() }) {
          step = .installing
          Task {
            do {
              try await EmojiInputSource.setUp()
              step = .ready
            } catch {
              step = .failed
            }
          }
        }
        .disabled(step == .installing)
      }
    }
    .interactiveDismissDisabled(step == .installing)
  }
}
