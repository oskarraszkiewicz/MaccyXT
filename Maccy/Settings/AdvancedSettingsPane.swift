import AppKit
import SwiftUI
import Defaults

enum PreferencesLayout {
  static let inset = SettingsSpacing.inset
  static let listSpacing = SettingsSpacing.group

  /// Leave room for the native toolbar, title bar and sheet chrome on smaller displays.
  @MainActor static func height(upTo ideal: CGFloat) -> CGFloat {
    let screen = NSApp?.keyWindow?.screen ?? NSScreen.main
    return min(ideal, max(240, (screen?.visibleFrame.height ?? 900) - 145))
  }
}

extension EnvironmentValues {
  @Entry var preferencesWidth: CGFloat = 720
  @Entry var preferencesHeight: CGFloat? = nil
}

extension View {
  func preferencesViewport(upTo ideal: CGFloat, alignment: Alignment = .center) -> some View {
    modifier(PreferencesViewport(ideal: ideal, alignment: alignment))
  }
}

private struct PreferencesViewport: ViewModifier {
  @Environment(\.preferencesHeight) private var availableHeight
  let ideal: CGFloat
  let alignment: Alignment

  func body(content: Content) -> some View {
    let height = availableHeight.map { min(ideal, $0) } ?? PreferencesLayout.height(upTo: ideal)
    content.frame(height: height, alignment: alignment)
  }
}

struct PreferencesListActions<Add: View>: View {
  let selectionCount: Int
  let onDelete: () -> Void
  let onEdit: () -> Void
  @ViewBuilder let add: () -> Add

  var body: some View {
    HStack(spacing: SettingsSpacing.action) {
      ControlGroup {
        add()
        Button("Delete selected items", systemImage: "minus", action: onDelete)
          .disabled(selectionCount == 0)
          .help("Delete selected items")
      }
      .labelStyle(.iconOnly)
      .fixedSize()

      Button("Edit…", action: onEdit)
        .disabled(selectionCount != 1)
    }
    .controlSize(.regular)
  }
}

struct PreferencesEditor<Content: View, Actions: View>: View {
  let title: LocalizedStringKey
  let width: CGFloat
  var contentHeight: CGFloat?
  @ViewBuilder let content: () -> Content
  @ViewBuilder let actions: () -> Actions

  var body: some View {
    SettingsSheet(title: Text(title), width: width) {
      if let contentHeight {
        ScrollView {
          fields
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
        .frame(height: PreferencesLayout.height(upTo: contentHeight))
      } else {
        fields
      }
    } footer: {
      actions()
    }
  }

  private var fields: some View {
    VStack(alignment: .leading, spacing: SettingsSpacing.field, content: content)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct AdvancedSettingsPane: View {
  @Default(.pasteAsHashAlgorithms) private var pasteAsHashAlgorithms

  var body: some View {
    ScrollView {
      options
        .frame(maxWidth: 560, alignment: .leading)
        .padding(PreferencesLayout.inset)
        .frame(maxWidth: .infinity)
    }
    .preferencesViewport(upTo: 280)
  }

  private var options: some View {
    VStack(alignment: .leading, spacing: SettingsSpacing.field) {
      Defaults.Toggle(key: .ignoreEvents) {
        Text("TurnOff", tableName: "AdvancedSettings")
      }
      .help(Text("TurnOffViaMenuIconDescription", tableName: "AdvancedSettings"))

      Divider()

      Defaults.Toggle(key: .clearOnQuit) {
        Text("ClearHistoryOnQuit", tableName: "AdvancedSettings")
      }.help(Text("ClearHistoryOnQuitTooltip", tableName: "AdvancedSettings"))

      Defaults.Toggle(key: .clearSystemClipboard) {
        Text("ClearSystemClipboard", tableName: "AdvancedSettings")
      }.help(Text("ClearSystemClipboardTooltip", tableName: "AdvancedSettings"))

      Divider()

      SettingsHeading(Text("PasteAsHashAlgorithms", tableName: "AdvancedSettings"), style: .section)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)]) {
        ForEach(HashAlgorithm.allCases) { algorithm in
          Toggle(isOn: hashAlgorithmBinding(for: algorithm)) {
            Text(algorithm.title)
          }
        }
      }
    }
  }

  private func hashAlgorithmBinding(for algorithm: HashAlgorithm) -> Binding<Bool> {
    Binding(
      get: { pasteAsHashAlgorithms.contains(algorithm) },
      set: { enabled in
        if enabled {
          pasteAsHashAlgorithms.insert(algorithm)
        } else {
          pasteAsHashAlgorithms.remove(algorithm)
        }
      }
    )
  }
}
