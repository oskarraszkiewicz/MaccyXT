import SwiftUI
import Defaults
import KeyboardShortcuts
import Settings
import Sparkle

private struct UpdateSettings: View {
  let controller: SPUStandardUpdaterController
  @State private var enabled = false

  var body: some View {
    HStack {
      Toggle("Automatically update MaccyXT", isOn: Binding(get: { enabled }, set: { value in
        controller.updater.automaticallyChecksForUpdates = value
        controller.updater.automaticallyDownloadsUpdates = value
        enabled = value
      }))
      Button("Check for Updates…") { UpdateCheckAction(controller: controller).perform() }
    }
    .onAppear {
      enabled = controller.updater.automaticallyChecksForUpdates && controller.updater.automaticallyDownloadsUpdates
    }
  }
}

struct GeneralSettingsPane: View {
  @Environment(\.preferencesWidth) private var preferencesWidth
  @Default(.searchMode) private var searchMode
  @Default(.searchAccessMode) private var searchAccessMode
  @Default(.defaultCurrency) private var defaultCurrency
  @Default(.emojiSkinTone) private var emojiSkinTone
  @State private var launchAtLogin = LaunchAtLogin.isRegistered

  var body: some View {
    ScrollView {
      options
        .frame(maxWidth: .infinity)
    }
    .preferencesViewport(upTo: 600)
  }

  private var options: some View {
    Settings.Container(contentWidth: min(620, preferencesWidth - 60)) {
      Settings.Section(title: "", bottomDivider: true) {
        if let controller = AppState.shared.appDelegate?.updaterController {
          UpdateSettings(controller: controller)
        }
        Toggle(isOn: $launchAtLogin) {
          Text("LaunchAtLogin", tableName: "GeneralSettings")
        }
        .onChange(of: launchAtLogin) { _, enabled in
          Defaults[.launchAtLogin] = enabled
          if LaunchAtLogin.apply(desired: enabled) != nil {
            Defaults[.launchAtLogin] = !enabled
            launchAtLogin = !enabled
            AppState.shared.appDelegate?.showToast(String(localized: "Could not update the launch at login setting."))
          }
        }
      }

      Settings.Section(label: { Text("Open", tableName: "GeneralSettings") }) {
        ShortcutRecorder(for: .popup, onChange: { newShortcut in
          if newShortcut == nil {
            AppState.shared.popup.deinitEventsMonitor()
          } else {
            AppState.shared.popup.initEventsMonitor()
          }
        })
          .help(Text("OpenTooltip", tableName: "GeneralSettings"))
          .frame(width: 250)
          .accessibilityLabel(Text("Open", tableName: "GeneralSettings"))
      }

      Settings.Section(
        label: { Text("QuickSearchShortcut", tableName: "GeneralSettings") }
      ) {
        ShortcutRecorder(for: .quickSearch)
          .frame(width: 250)
          .accessibilityLabel(Text("QuickSearchShortcut", tableName: "GeneralSettings"))
      }

      Settings.Section(label: { Text("Pin", tableName: "GeneralSettings") }) {
        ShortcutRecorder(for: .pin)
          .frame(width: 250)
          .accessibilityLabel(Text("Pin", tableName: "GeneralSettings"))
      }
      Settings.Section(label: { Text("Delete", tableName: "GeneralSettings") }) {
        ShortcutRecorder(for: .delete)
          .frame(width: 250)
          .accessibilityLabel(Text("Delete", tableName: "GeneralSettings"))
      }
      Settings.Section(
        bottomDivider: true,
        label: { Text("ShowPreview", tableName: "GeneralSettings") }
      ) {
        ShortcutRecorder(for: .togglePreview)
          .frame(width: 250)
          .accessibilityLabel(Text("ShowPreview", tableName: "GeneralSettings"))
      }

      Settings.Section(
        bottomDivider: true,
        label: { Text("Emoji & Characters") }
      ) {
        VStack(alignment: .leading, spacing: 8) {
          ShortcutRecorder(for: .characterPicker)
            .frame(width: 250)
            .accessibilityLabel(Text("Emoji and character picker shortcut"))
          Picker(selection: $emojiSkinTone) {
            ForEach(EmojiSkinTone.allCases, id: \.self) { tone in
              Text("\(tone.preview)  \(tone.title)").tag(tone)
            }
          } label: {
            Text("EmojiSkinTone", tableName: "GeneralSettings")
          }
        }
        .onChange(of: emojiSkinTone) { _, _ in
          UnicodeCatalog.shared.refreshSkinTone()
          AppState.shared.quickSearch.update(query: AppState.shared.history.searchQuery)
        }
      }

      Settings.Section(label: { Text("ClipboardSearchMode", tableName: "GeneralSettings") }) {
        Picker(selection: $searchMode) {
          ForEach(Search.Mode.allCases) { mode in
            Text(mode.description)
          }
        } label: {
          Text("ClipboardSearchMode", tableName: "GeneralSettings")
        }
        .labelsHidden()
        .frame(width: 250, alignment: .leading)
      }

      Settings.Section(label: { Text("ExternalSearchMode", tableName: "GeneralSettings") }) {
        Picker(selection: $searchAccessMode) {
          ForEach(SearchAccessMode.allCases, id: \.self) { mode in
            Text(mode.title).tag(mode)
          }
        } label: {
          Text("ExternalSearchMode", tableName: "GeneralSettings")
        }
        .labelsHidden()
        .frame(width: 250, alignment: .leading)
        .onChange(of: searchAccessMode) { _, _ in
          AppState.shared.quickSearch.update(query: AppState.shared.history.searchQuery)
        }
      }

      Settings.Section(
        bottomDivider: true,
        label: { Text("DefaultCurrency", tableName: "GeneralSettings") }
      ) {
        CurrencyPicker(selection: $defaultCurrency)
          .frame(width: 250, height: 26, alignment: .leading)
          .help(Text("CurrencySearchHelp", tableName: "GeneralSettings"))
          .onChange(of: defaultCurrency) { _, _ in
            AppState.shared.quickSearch.update(query: AppState.shared.history.searchQuery)
          }
      }

      Settings.Section(
        bottomDivider: true,
        label: { Text("Behavior", tableName: "GeneralSettings") }
      ) {
        Defaults.Toggle(key: .pasteByDefault) {
          Text("PasteAutomatically", tableName: "GeneralSettings")
        }
        .fixedSize(horizontal: false, vertical: true)

        Defaults.Toggle(key: .removeFormattingByDefault) {
          Text("PasteWithoutFormatting", tableName: "GeneralSettings")
        }
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
