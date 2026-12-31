import AppKit
import SwiftUI
import Defaults
import Settings

struct AppearanceSettingsPane: View {
  @Environment(\.preferencesWidth) private var preferencesWidth
  private let viewportHeight: CGFloat
  @Default(.popupPosition) private var popupAt
  @Default(.popupScreen) private var popupScreen
  @Default(.pinTo) private var pinTo
  @Default(.imageMaxHeight) private var imageHeight
  @Default(.openPreviewAutomatically) private var openPreviewAutomatically
  @Default(.previewDelay) private var previewDelay
  @Default(.highlightMatch) private var highlightMatch
  @Default(.menuIcon) private var menuIcon
  @Default(.showInStatusBar) private var showInStatusBar
  @Default(.showSearch) private var showSearch
  @Default(.searchVisibility) private var searchVisibility
  @Default(.showFooter) private var showFooter
  @Default(.windowPosition) private var windowPosition
  @Default(.showApplicationIcons) private var showApplicationIcons

  @State private var screens = NSScreen.screens

  init(viewportHeight: CGFloat = 510) {
    self.viewportHeight = viewportHeight
  }

  private let imageHeightFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.minimum = 1
    formatter.maximum = 200
    return formatter
  }()

  private let previewDelayFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.minimum = 200
    formatter.maximum = 100_000
    return formatter
  }()

  var body: some View {
    ScrollView {
      options
        .frame(maxWidth: .infinity)
    }
    .preferencesViewport(upTo: viewportHeight)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
      screens = NSScreen.screens
    }
  }

  private var options: some View {
    Settings.Container(contentWidth: min(650, preferencesWidth - 60)) {
      Settings.Section(label: { Text("PopupAt", tableName: "AppearanceSettings") }) {
        HStack {
          Picker("", selection: $popupAt) {
            ForEach(PopupPosition.allCases) { position in
              if position == .center || position == .lastPosition, screens.count > 1 {
                screenPicker(for: position)
              } else {
                Text(position.description)
              }
            }
          }
          .labelsHidden()
          .frame(width: 248, alignment: .leading)
          .accessibilityLabel(Text("PopupAt", tableName: "AppearanceSettings"))

          if popupAt == .lastPosition {
            Button {
              _windowPosition.reset()
            } label: {
              Image(systemName: "arrow.uturn.backward.circle.fill")
                .imageScale(.large)
            }
            .buttonStyle(.borderless)
            .help(Text("PopupAtLastLocationReset", tableName: "AppearanceSettings"))
            .accessibilityLabel(Text("PopupAtLastLocationReset", tableName: "AppearanceSettings"))
            .disabled(windowPosition == _windowPosition.defaultValue)
          }
        }
      }

      Settings.Section(label: { Text("PinTo", tableName: "AppearanceSettings") }) {
        Picker("", selection: $pinTo) {
          ForEach(PinsPosition.allCases) { position in
            Text(position.description)
          }
        }
        .labelsHidden()
        .frame(width: 248, alignment: .leading)
        .accessibilityLabel(Text("PinTo", tableName: "AppearanceSettings"))
      }

      Settings.Section(label: { Text("ImageHeight", tableName: "AppearanceSettings") }) {
        HStack {
          TextField("", value: $imageHeight, formatter: imageHeightFormatter)
            .frame(width: 120)
            .accessibilityLabel(Text("ImageHeight", tableName: "AppearanceSettings"))
          Text(verbatim: "pt").foregroundStyle(.secondary)
          Stepper("", value: $imageHeight, in: 1...200)
            .labelsHidden()
            .accessibilityLabel(Text("ImageHeight", tableName: "AppearanceSettings"))
        }
      }

      Settings.Section(title: "") {
        Defaults.Toggle(key: .openPreviewAutomatically) {
          Text("OpenPreviewAutomatically", tableName: "AppearanceSettings")
        }
        if openPreviewAutomatically {
          HStack {
            Text("PreviewDelay", tableName: "AppearanceSettings")
            TextField("", value: $previewDelay, formatter: previewDelayFormatter)
              .frame(width: 80)
              .accessibilityLabel(Text("PreviewDelay", tableName: "AppearanceSettings"))
            Text(verbatim: "ms").foregroundStyle(.secondary)
            Stepper("", value: $previewDelay, in: 200...100_000)
              .labelsHidden()
              .accessibilityLabel(Text("PreviewDelay", tableName: "AppearanceSettings"))
          }
        }
      }

      Settings.Section(
        bottomDivider: true,
        label: { Text("HighlightMatches", tableName: "AppearanceSettings") }
      ) {
        Picker("", selection: $highlightMatch) {
          ForEach(HighlightMatch.allCases) { match in
            Text(match.description)
          }
        }
        .labelsHidden()
        .frame(width: 248, alignment: .leading)
        .accessibilityLabel(Text("HighlightMatches", tableName: "AppearanceSettings"))
      }

      Settings.Section(title: "") {
        Defaults.Toggle(key: .showSpecialSymbols) {
          Text("ShowSpecialSymbols", tableName: "AppearanceSettings")
        }
        .help(Text("ShowSpecialSymbolsTooltip", tableName: "AppearanceSettings"))

        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Defaults.Toggle(key: .showInStatusBar) {
            Text("ShowMenuIcon", tableName: "AppearanceSettings")
          }

          if showInStatusBar {
            Picker("", selection: $menuIcon) {
              ForEach(MenuIcon.allCases) { icon in
                Image(nsImage: icon.image)
              }
            }
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel(Text("ShowMenuIcon", tableName: "AppearanceSettings"))
          }
        }

        if showInStatusBar {
          Defaults.Toggle(key: .showRecentCopyInMenuBar) {
            Text("ShowRecentCopyInMenuBar", tableName: "AppearanceSettings")
          }
        }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Defaults.Toggle(key: .showSearch) {
            Text("ShowSearchField", tableName: "AppearanceSettings")
          }

          if showSearch {
            Picker("", selection: $searchVisibility) {
              ForEach(SearchVisibility.allCases) { type in
                Text(type.description)
              }
            }
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel(Text("ShowSearchField", tableName: "AppearanceSettings"))
          }
        }
        Defaults.Toggle(key: .showApplicationIcons) {
          Text("ShowApplicationIcons", tableName: "AppearanceSettings")
        }
        Defaults.Toggle(key: .showHexColorSwatch) {
          Text("ShowHexColorSwatch", tableName: "AppearanceSettings")
        }

        Defaults.Toggle(key: .showFooter) {
          Text("ShowFooter", tableName: "AppearanceSettings")
        }
        if !showFooter {
          Text("OpenPreferencesWarning", tableName: "AppearanceSettings")
            .fixedSize(horizontal: false, vertical: true)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  @ViewBuilder
  private func screenPicker(for position: PopupPosition) -> some View {
    let screenBinding: Binding<Int> = Binding {
      return popupScreen
    } set: {
      popupScreen = $0
      popupAt = position
    }

    Picker(selection: screenBinding) {
      Text(labelForScreen(index: 0))
        .tag(0)

      ForEach(screens.indices, id: \.self) { index in
        Text(labelForScreen(index: index + 1))
          .tag(index + 1)
      }
    } label: {
      if popupAt == position {
        Text("\(position.description) (\(labelForScreen(index: popupScreen)))")
      } else {
        Text(position.description)
      }
    }
  }

  private func labelForScreen(index screenIndex: Int) -> String {
    if screenIndex > 0, screens.indices.contains(screenIndex - 1) {
      return screens[screenIndex - 1].localizedName
    }
    return String(localized: "ActiveScreen", table: "AppearanceSettings")
  }
}
