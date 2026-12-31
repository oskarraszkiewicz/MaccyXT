import SwiftUI
import Security

@main
enum MaccyLauncher {
  @MainActor static func main() {
    #if !DEBUG
    let source = Bundle.main.bundleURL
    let files = FileManager.default
    let folder = URL(fileURLWithPath: "/Applications", isDirectory: true)
    let target = folder.appendingPathComponent("MaccyXT.app")
    let installedLaunch = "--maccyxt-installed-launch"
    let destinations = files.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
    if !AppDelegate.isTesting, source.pathExtension == "app",
       !CommandLine.arguments.contains(installedLaunch),
       source.standardizedFileURL.path != target.path,
       !destinations.contains(where: { source.path.hasPrefix($0.path + "/") }),
       !source.path.contains("/Build/Products/"), !source.path.contains("/Contents/") {
      // Gatekeeper can translocate even the installed copy on later launches.
      // Never replace a live installation with the same signed build.
      if source.pathComponents.contains("AppTranslocation"),
         let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
         let build = Int(version), let installed = try? verifiedBuild(target), installed == build {
        MaccyApp.main()
        return
      }
      let app = NSApplication.shared
      let alert = NSAlert()
      let updating = files.fileExists(atPath: target.path)
      alert.messageText = updating ? String(localized: "Update MaccyXT in Applications?") :
        String(localized: "Install MaccyXT in Applications?")
      alert.addButton(withTitle: updating ? String(localized: "Update") : String(localized: "Install"))
      alert.addButton(withTitle: String(localized: "Run Here"))
      alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
      app.activate(ignoringOtherApps: true)
      switch alert.runModal() {
      case .alertFirstButtonReturn:
        do {
          let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: folder, create: true)
          defer { try? files.removeItem(at: staging) }
          let copy = staging.appendingPathComponent("MaccyXT.app")
          try files.copyItem(at: source, to: copy)
          let build = try verifiedBuild(copy)
          if updating {
            guard try verifiedBuild(target) <= build else {
              throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
            }
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: "xyz.raszkiewicz.MaccyExtended")
              where running.bundleURL?.path == target.path {
              let pid = running.processIdentifier
              _ = running.terminate()
              let deadline = ContinuousClock.now + .seconds(5)
              while !running.isTerminated {
                // AppKit can lag behind process exit before NSApplication.run().
                if pid > 0 && kill(pid, 0) == -1 && errno == ESRCH { break }
                guard ContinuousClock.now < deadline else {
                  let warning = NSAlert()
                  warning.messageText = String(localized: "Quit MaccyXT in Applications, then try the update again.")
                  warning.runModal()
                  return
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
              }
            }
            _ = try files.replaceItemAt(target, withItemAt: copy, options: .usingNewMetadataOnly)
          } else {
            try files.moveItem(at: copy, to: target)
          }
          let configuration = NSWorkspace.OpenConfiguration()
          configuration.arguments = [installedLaunch]
          configuration.createsNewApplicationInstance = true
          NSWorkspace.shared.openApplication(at: target, configuration: configuration) { _, error in
            DispatchQueue.main.async {
              if let error { NSAlert(error: error).runModal() }
              exit(error == nil ? 0 : 1)
            }
          }
          app.run()
          return
        } catch {
          NSAlert(error: error).runModal()
          return
        }
      case .alertSecondButtonReturn: break
      default: return
      }
    }
    #endif
    MaccyApp.main()
  }

  private static func verifiedBuild(_ url: URL) throws -> Int {
    var code: SecStaticCode?
    var requirement: SecRequirement?
    let rule = "anchor apple generic and identifier \"xyz.raszkiewicz.MaccyExtended\" and certificate leaf[subject.OU] = \"JRKN97YM52\""
    guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
          SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
          SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
          SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), requirement) == errSecSuccess,
          let value = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
          let build = Int(value) else { throw CocoaError(.fileReadCorruptFile) }
    return build
  }
}

struct MaccyApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

  // SwiftUI requires a scene; AppDelegate owns the visible menu bar item.
  @State private var hiddenMenu: Bool = false

  var body: some Scene {
    MenuBarExtra("", isInserted: $hiddenMenu) {
      EmptyView()
    }
    .commands {
      CommandGroup(after: .appInfo) {
        Button("Check for Updates…") {
          UpdateCheckAction(controller: appDelegate.updaterController).perform()
        }
      }
    }
  }
}
