import SwiftUI
import Defaults
import Settings

struct StorageSettingsPane: View {
  @Environment(\.preferencesWidth) private var preferencesWidth
  @Default(.enabledPasteboardTypes) private var enabledTypes
  @Default(.size) private var size
  @Default(.sortBy) private var sortBy

  @State private var storageSize = ""

  private static let sizeFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.minimum = NSNumber(value: 1)
    formatter.maximum = NSNumber(value: HistorySizeLimits.maximum)
    return formatter
  }()

  var body: some View {
    Settings.Container(contentWidth: min(620, preferencesWidth - 60)) {
      Settings.Section(
        bottomDivider: true,
        label: { Text("Save", tableName: "StorageSettings") }
      ) {
        Toggle(
          isOn: Self.enabledBinding(for: .files, in: $enabledTypes),
          label: { Text("Files", tableName: "StorageSettings") }
        )
        Toggle(
          isOn: Self.enabledBinding(for: .images, in: $enabledTypes),
          label: { Text("Images", tableName: "StorageSettings") }
        )
        Toggle(
          isOn: Self.enabledBinding(for: .text, in: $enabledTypes),
          label: { Text("Text", tableName: "StorageSettings") }
        )
      }

      Settings.Section(label: { Text("Size", tableName: "StorageSettings") }) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          TextField("", value: $size, formatter: Self.sizeFormatter)
            .frame(width: 80)
            .help(Text("SizeTooltip", tableName: "StorageSettings"))
            .accessibilityLabel(Text("Size", tableName: "StorageSettings"))
          Stepper("", value: $size, in: 1...HistorySizeLimits.maximum)
            .labelsHidden()
            .accessibilityLabel(Text("Size", tableName: "StorageSettings"))
          Text(storageSize)
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(Text("CurrentSizeTooltip", tableName: "StorageSettings"))
            .task {
              let size = await Storage.shared.formattedSize()
              if !Task.isCancelled { storageSize = size }
            }
        }
      }

      Settings.Section(label: { Text("SortBy", tableName: "StorageSettings") }) {
        Picker("", selection: $sortBy) {
          ForEach(Sorter.By.allCases) { mode in
            Text(mode.description)
          }
        }
        .labelsHidden()
        .frame(width: 250, alignment: .leading)
        .accessibilityLabel(Text("SortBy", tableName: "StorageSettings"))
      }
    }
  }

  static func enabledBinding(
    for group: StorageType, in types: Binding<Set<NSPasteboard.PasteboardType>>
  ) -> Binding<Bool> {
    Binding(
      get: { types.wrappedValue.isSuperset(of: group.types) },
      set: { enabled in
        let current = types.wrappedValue
        let updated = enabled ? current.union(group.types) : current.subtracting(group.types)
        if updated != current { types.wrappedValue = updated }
      }
    )
  }
}
