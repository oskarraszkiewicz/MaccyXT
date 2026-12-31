import Defaults
import SwiftUI

struct IgnorePasteboardTypesSettingsView: View {
  @Default(.ignoredPasteboardTypes) private var ignoredPasteboardTypes

  @FocusState private var focus: String.ID?
  @State private var edits: [String: String] = [:]
  @State private var selection = ""

  var body: some View {
    VStack(alignment: .leading, spacing: PreferencesLayout.listSpacing) {
      List(selection: $selection) {
        ForEach(ignoredPasteboardTypes.sorted()) { type in
          TextField("", text: Binding(
            get: { edits[type] ?? type },
            set: { edits[type] = $0 })
          )
          .onSubmit {
            ignoredPasteboardTypes = Self.replacing(type, with: edits[type], in: ignoredPasteboardTypes)
            edits.removeValue(forKey: type)
          }
          .focused($focus, equals: type)
        }
      }
      .listStyle(.bordered)
      .onDeleteCommand {
        remove(selection)
      }

      HStack(spacing: SettingsSpacing.action) {
        ControlGroup {
          Button("", systemImage: "plus") {
            let exampleType = "com.example.type"
            ignoredPasteboardTypes.insert(exampleType)
            focus = exampleType
          }
          Button("", systemImage: "minus") {
            remove(selection)
          }
          .disabled(!ignoredPasteboardTypes.contains(selection))
        }
        .fixedSize()

        Spacer()

        Button {
          edits.removeAll()
          selection = ""
          Defaults.reset(.ignoredPasteboardTypes)
        } label: {
          Text("Reset")
        }
      }
    }
    .padding(12)
  }

  private func remove(_ type: String?) {
    guard let type else { return }

    ignoredPasteboardTypes.remove(type)
    edits.removeValue(forKey: type)
    if selection == type { selection = "" }
  }

  static func replacing(_ type: String, with edit: String?, in types: Set<String>) -> Set<String> {
    guard types.contains(type), let edit, !edit.isEmpty, edit != type else { return types }
    var result = types
    result.remove(type)
    result.insert(edit)
    return result
  }
}
