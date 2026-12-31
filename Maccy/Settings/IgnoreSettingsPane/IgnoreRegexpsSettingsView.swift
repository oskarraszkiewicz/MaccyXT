import SwiftUI
import Defaults

struct IgnoreRegexpsSettingsView: View {
  @Default(.ignoreRegexp) private var ignoredRegexps

  @FocusState private var focus: String.ID?
  @State private var edits: [String: String] = [:]
  @State private var validationError: String?
  @State private var selection = ""

  var body: some View {
    VStack(alignment: .leading, spacing: PreferencesLayout.listSpacing) {
      List(selection: $selection) {
        ForEach(ignoredRegexps) { regexp in
          TextField("", text: Binding(
            get: { edits[regexp] ?? regexp },
            set: { edits[regexp] = $0 })
          ).onSubmit {
            let edit = edits[regexp] ?? regexp
            do {
              _ = try NSRegularExpression(pattern: edit)
            } catch {
              validationError = error.localizedDescription
              return
            }
            guard !edit.isEmpty else { return }
            validationError = nil
            let regexps = ignoredRegexps
            let updated = Self.replacing(regexp, with: edit, in: regexps)
            if updated != regexps {
              ignoredRegexps = updated
            }
            edits.removeValue(forKey: regexp)
          }.focused($focus, equals: regexp)
        }
      }
      .listStyle(.bordered)
      .onDeleteCommand {
        remove(selection)
      }

      ControlGroup {
        Button("", systemImage: "plus") {
          if !ignoredRegexps.contains("^[a-zA-Z0-9]{50}$") {
            ignoredRegexps.append("^[a-zA-Z0-9]{50}$")
          }
          focus = "^[a-zA-Z0-9]{50}$"
        }
        Button("", systemImage: "minus") {
          remove(selection)
        }
        .disabled(!ignoredRegexps.contains(selection))
      }
      .fixedSize()

      if let validationError {
        Text(validationError)
          .foregroundStyle(.red)
          .font(.caption)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(12)
  }

  private func remove(_ regexp: String) {
    ignoredRegexps.removeAll(where: { $0 == regexp })
    edits.removeValue(forKey: regexp)
  }

  static func replacing(_ regexp: String, with edit: String, in regexps: [String]) -> [String] {
    var result = regexps.filter { $0 != regexp }
    if !result.contains(edit) {
      result.append(edit)
    }
    return result
  }
}
