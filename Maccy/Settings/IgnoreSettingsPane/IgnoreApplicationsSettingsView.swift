import SwiftUI
import Defaults
import os

struct IgnoreApplicationsSettingsView: View {
  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "xyz.raszkiewicz.MaccyExtended",
    category: "IgnoreSettings"
  )

  @Default(.ignoredApps) private var ignoredApps

  @State private var isAdding = false
  @State private var selection = ""

  var body: some View {
    VStack(alignment: .leading, spacing: PreferencesLayout.listSpacing) {
      List(selection: $selection) {
        ForEach($ignoredApps) { $app in
          if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
            Label(
              title: {
                Text(NSWorkspace.shared.applicationName(url: url))
                  .lineLimit(1)
              },
              icon: {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                  .resizable()
                  .scaledToFit()
                  .frame(width: 24, height: 24)
              }
            )
            .padding(.vertical, 4)
            .tag(app)
          } else {
            Label(
              title: { Text(app).lineLimit(1) },
              icon: { Image(systemName: "questionmark.circle").frame(width: 24, height: 24) }
            )
            .padding(.vertical, 4)
            .tag(app)
          }
        }
      }
      .listStyle(.bordered)
      .onDeleteCommand {
        remove(selection)
      }

      HStack(spacing: SettingsSpacing.action) {
        ControlGroup {
          Button("", systemImage: "plus") {
            isAdding = true
          }

          Button("", systemImage: "minus") {
            remove(selection)
          }
          .disabled(!ignoredApps.contains(selection))
        }
        .fixedSize()
        .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications", isDirectory: true))
        .fileImporter(
          isPresented: $isAdding,
          allowedContentTypes: [.application]
        ) { result in
          switch result {
          case .success(let appUrl):
            if let bundle = Bundle(path: appUrl.path),
               let bundleIdentifier = bundle.bundleIdentifier,
               !ignoredApps.contains(bundleIdentifier) {
              ignoredApps.append(bundleIdentifier)
            }
          case .failure(let error):
            Self.logger.error("Failed to select application: \(error.localizedDescription, privacy: .private)")
          }
        }

        Defaults.Toggle(key: .ignoreAllAppsExceptListed) {
          Text("IgnoredAllAppsExceptListed", tableName: "IgnoreSettings")
        }
      }

      Text("IgnoredAppsDescription", tableName: "IgnoreSettings")
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.secondary)
        .font(.caption)
    }
    .padding(12)
  }

  private func remove(_ app: String?) {
    guard let app else { return }

    ignoredApps.removeAll(where: { $0 == app })
  }
}
