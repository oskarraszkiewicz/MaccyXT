import AppKit
import Defaults
import KeyboardShortcuts
import SwiftUI

enum SearchAccessMode: String, CaseIterable, Defaults.Serializable {
  case noSearch
  case applications
  case applicationsAndFiles

  var title: LocalizedStringKey {
    switch self {
    case .noSearch: "onboarding_search_none"
    case .applications: "onboarding_search_applications"
    case .applicationsAndFiles: "onboarding_search_applications_and_files"
    }
  }
}

final class UserAccessStore {
  static let shared = UserAccessStore()

  private let bookmarksKey = "searchAccess.bookmarks"
  private var accessedURLs: [String: URL] = [:]

  var fileSearchScopes: [URL] {
    [
      FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
      FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
      FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    ].compactMap { $0 }.compactMap { accessibleURL(for: $0) }
  }

  var applicationSearchScopes: [URL] {
    var seenPaths = Set<String>()
    return FileManager.default.urls(for: .applicationDirectory, in: .allDomainsMask)
      .map { accessibleURL(for: $0) ?? $0 }
      .filter { url in
        var isDirectory: ObjCBool = false
        let path = url.standardizedFileURL.path
        return seenPaths.insert(path).inserted
          && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
          && isDirectory.boolValue
      }
  }

  func hasFileAccess(to url: URL) -> Bool {
    accessibleURL(for: url) != nil
  }

  func requestFolderAccess(
    to folder: URL,
    title: String,
    completion: @escaping (Bool) -> Void
  ) {
    if hasFileAccess(to: folder) {
      completion(true)
      return
    }

    let panel = NSOpenPanel()
    panel.message = title
    panel.prompt = NSLocalizedString("onboarding_allow_button", comment: "")
    panel.directoryURL = folder.deletingLastPathComponent()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false

    panel.begin { [weak self] response in
      guard response == .OK, let selectedURL = panel.url else {
        completion(false)
        return
      }

      completion(self?.storeAccess(to: selectedURL, forKey: folder.standardizedFileURL.path) == true)
    }
  }

  func startAccessingStoredLocations() {
    let bookmarks = Defaults.Keys.preferencesSuite.dictionary(forKey: bookmarksKey) as? [String: Data] ?? [:]
    for (key, data) in bookmarks {
      var isStale = false
      guard let url = try? URL(
        resolvingBookmarkData: data,
        options: [.withSecurityScope],
        relativeTo: nil,
        bookmarkDataIsStale: &isStale
      ) else { continue }

      guard url.startAccessingSecurityScopedResource() || FileManager.default.isReadableFile(atPath: url.path) else {
        continue
      }
      accessedURLs[key] = url
      if isStale {
        _ = storeAccess(to: url, forKey: key)
      }
    }
  }

  private func accessibleURL(for url: URL) -> URL? {
    let standardizedURL = url.standardizedFileURL
    if FileManager.default.isReadableFile(atPath: standardizedURL.path) {
      return standardizedURL
    }
    return accessedURLs[standardizedURL.path]
  }

  private func storeAccess(to url: URL, forKey key: String) -> Bool {
    let standardizedURL = url.standardizedFileURL
    guard let data = try? standardizedURL.bookmarkData(
      options: [.withSecurityScope],
      includingResourceValuesForKeys: nil,
      relativeTo: nil
    ) else { return false }

    var bookmarks = Defaults.Keys.preferencesSuite.dictionary(forKey: bookmarksKey) as? [String: Data] ?? [:]
    bookmarks[key] = data
    Defaults.Keys.preferencesSuite.set(bookmarks, forKey: bookmarksKey)
    _ = standardizedURL.startAccessingSecurityScopedResource()
    accessedURLs[key] = standardizedURL
    return true
  }
}

final class OnboardingWindowController: NSWindowController {
  init(onFinish: @escaping () -> Void) {
    let style: NSWindow.StyleMask = [.titled, .closable, .resizable]
    let available = (NSScreen.main?.visibleFrame).map {
      NSWindow.contentRect(forFrameRect: $0, styleMask: style).size
    } ?? NSSize(width: 580, height: 430)
    let initial = NSSize(width: min(580, available.width), height: min(430, available.height))
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: initial),
      styleMask: style,
      backing: .buffered,
      defer: false
    )
    window.title = "MaccyXT"
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: OnboardingView(onFinish: onFinish))
    host.sizingOptions = []
    window.contentView = host
    window.contentMinSize = NSSize(width: min(480, initial.width), height: min(360, initial.height))
    window.setContentSize(initial)

    super.init(window: window)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

struct OnboardingView: View {
  let onFinish: () -> Void

  @State private var pasteByDefault = Defaults[.pasteByDefault]
  @State private var searchAccessMode = Defaults[.searchAccessMode]
  @State private var replaceSpotlight = false
  @State private var showingPermissions = false
  @State private var requestingAccess = false
  @State private var isPostEventAllowed = Accessibility.isPostEventAllowed

  private var needsPermissions: Bool {
    pasteByDefault || searchAccessMode == .applicationsAndFiles
  }

  private var folders: [(title: String, url: URL)] {
    guard searchAccessMode != .noSearch else { return [] }
    var result: [(String, URL)] = []
    if searchAccessMode == .applicationsAndFiles {
      let directories: [(String, FileManager.SearchPathDirectory)] = [
        ("onboarding_permission_downloads", .downloadsDirectory),
        ("onboarding_permission_documents", .documentDirectory),
        ("onboarding_permission_desktop", .desktopDirectory)
      ]
      for (title, directory) in directories {
        if let url = FileManager.default.urls(for: directory, in: .userDomainMask).first {
          result.append((title, url))
        }
      }
    }
    return result
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable()
          .frame(width: 44, height: 44)
          .accessibilityHidden(true)
        Text(LocalizedStringKey(showingPermissions ? "onboarding_permissions_title" : "onboarding_title"))
          .font(.title2.bold())
      }

      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if showingPermissions {
            permissions
          } else {
            options
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 2)
        .padding(.vertical, 4)
      }

      Divider()
      HStack {
        if showingPermissions {
          Button("onboarding_back") { showingPermissions = false }
        }
        Spacer()
        Button(action: advance) {
          Text(LocalizedStringKey(!showingPermissions && needsPermissions ? "onboarding_next" : "onboarding_done"))
        }
        .keyboardShortcut(.defaultAction)
      }
      .disabled(requestingAccess)
    }
    .padding(24)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      isPostEventAllowed = Accessibility.isPostEventAllowed
    }
  }

  @ViewBuilder
  private var options: some View {
    VStack(alignment: .leading, spacing: 6) {
      Picker("onboarding_paste_title", selection: $pasteByDefault) {
        Text("onboarding_copy_and_paste").tag(true)
        Text("onboarding_copy_only").tag(false)
      }
      .pickerStyle(.segmented)
      let description: LocalizedStringKey = pasteByDefault
        ? "onboarding_copy_and_paste_description" : "onboarding_copy_only_description"
      Text(description)
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    Picker(selection: $searchAccessMode) {
      ForEach(SearchAccessMode.allCases, id: \.self) { mode in
        Text(mode.title).tag(mode)
      }
    } label: {
      Text("ExternalSearchMode", tableName: "GeneralSettings")
    }

    Toggle("onboarding_spotlight_title", isOn: $replaceSpotlight)
    if replaceSpotlight {
      Text("onboarding_spotlight_description")
        .font(.callout)
        .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder
  private var permissions: some View {
    if searchAccessMode == .applicationsAndFiles {
      Text("Full Disk Access lets MaccyXT read protected files beyond your search folders. You can allow individual folders instead.")
        .font(.callout)
      HStack {
        Button("Full Disk Access…") {
          if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
          }
        }
      }
    }
    ForEach(folders, id: \.title) { folder in
      Button {
        requestAccess(to: folder)
      } label: {
        PermissionStatus(title: LocalizedStringKey(folder.title),
                         isComplete: UserAccessStore.shared.hasFileAccess(to: folder.url))
      }
      .disabled(requestingAccess)
    }
    if pasteByDefault {
      PermissionStatus(title: "onboarding_permission_accessibility", isComplete: isPostEventAllowed)
    }
    if requestingAccess {
      ProgressView("onboarding_permissions_collecting")
        .controlSize(.small)
    }
  }

  private func requestAccess(to folder: (title: String, url: URL)) {
    requestingAccess = true
    let title = String(
      format: NSLocalizedString("onboarding_folder_panel_title", comment: ""),
      NSLocalizedString(folder.title, comment: "")
    )
    UserAccessStore.shared.requestFolderAccess(to: folder.url, title: title) { _ in
      requestingAccess = false
    }
  }

  private func advance() {
    if !showingPermissions {
      Defaults[.pasteByDefault] = pasteByDefault
      Defaults[.searchAccessMode] = searchAccessMode
      if needsPermissions {
        showingPermissions = true
        if pasteByDefault && !Accessibility.isPostEventAllowed {
          _ = Accessibility.requestPostEventAccess()
          Accessibility.openSettings()
        }
        return
      }
    }

    Defaults[.replaceSpotlight] = replaceSpotlight
    if replaceSpotlight {
      KeyboardShortcuts.setShortcut(.init(.space, modifiers: [.command]), for: .quickSearch)
      NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
    Defaults[.onboardingCompleted] = true
    onFinish()
  }
}

private struct PermissionStatus: View {
  let title: LocalizedStringKey
  let isComplete: Bool

  var body: some View {
    Label {
      Text(title)
    } icon: {
      Image(systemName: isComplete ? "checkmark.circle.fill" : "circle")
        .foregroundStyle(isComplete ? .green : .secondary)
    }
  }
}
