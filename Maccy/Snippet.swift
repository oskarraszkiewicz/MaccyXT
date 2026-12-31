import AppKit
import Foundation
import Defaults
import Observation

struct Snippet: Codable, Identifiable, Equatable {
  var id: UUID = UUID()
  var name: String
  var content: String

  static func configurationID(_ id: UUID) -> String { "result|snippet|\(id.uuidString)" }
}

enum SnippetFieldKind: Equatable {
  case text
  case textArea
  case checkbox
  case date
  case select([String])
}

struct SnippetField: Identifiable, Equatable {
  let name: String
  let kind: SnippetFieldKind
  let defaultValue: String

  var id: String { name }
}

struct SnippetTemplate {
  static let clipboardFieldName = "clipboard"
  static let scriptFieldPrefix = "script:"

  let source: String
  let fields: [SnippetField]
  private let placeholders: [Placeholder]

  private struct Placeholder {
    let range: NSRange
    let field: SnippetField?
    let scriptCommand: String?
  }

  var isDynamic: Bool {
    !fields.isEmpty || !scriptCommandNames.isEmpty
      || placeholders.contains { $0.field?.name == Self.clipboardFieldName }
  }

  var scriptCommandNames: [String] {
    placeholders.compactMap(\.scriptCommand)
  }

  init(_ source: String) {
    self.source = source
    let placeholders = Self.parsePlaceholders(in: source)
    self.placeholders = placeholders
    fields = Self.parseFields(placeholders)
  }

  func render(values: [String: String], clipboard: String, scriptOutputs: [String: String] = [:]) -> String {
    guard !placeholders.isEmpty else { return source }
    let original = source as NSString
    var rendered = ""
    rendered.reserveCapacity(source.utf8.count)
    var position = 0
    // Append immutable source slices once. Editing the whole result backwards
    // repeatedly rescans Unicode indices and moves text, making rendering O(n²).
    for placeholder in placeholders {
      rendered += original.substring(with: NSRange(location: position, length: placeholder.range.location - position))
      if let command = placeholder.scriptCommand {
        rendered += scriptOutputs[command] ?? ""
      } else if let field = placeholder.field {
        rendered += field.name == Self.clipboardFieldName
          ? clipboard : (values[field.name] ?? field.defaultValue)
      } else {
        rendered += original.substring(with: placeholder.range)
      }
      position = NSMaxRange(placeholder.range)
    }
    rendered += original.substring(from: position)
    return rendered
  }

  // Whitespace is trimmed after capture. Overlapping \s* / [^{}]+? / \s*
  // quantifiers backtrack excessively on unclosed, whitespace-heavy input.
  private static let placeholderRegex = try? NSRegularExpression(pattern: #"\{\{([^{}]+)\}\}"#)

  private static func parsePlaceholders(in source: String) -> [Placeholder] {
    guard let regex = placeholderRegex else { return [] }
    let original = source as NSString
    return regex.matches(in: source, range: NSRange(location: 0, length: original.length)).map {
      let expression = original.substring(with: $0.range(at: 1))
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if expression.lowercased().hasPrefix(scriptFieldPrefix) {
        return Placeholder(range: $0.range, field: nil, scriptCommand:
          String(expression.dropFirst(scriptFieldPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines))
      }
      return Placeholder(range: $0.range, field: parse(expression), scriptCommand: nil)
    }
  }

  private static func parseFields(_ placeholders: [Placeholder]) -> [SnippetField] {
    var seen = Set<String>()
    return placeholders.compactMap { placeholder in
      guard let field = placeholder.field else { return nil }
      guard field.name != clipboardFieldName, !field.name.isEmpty, seen.insert(field.name).inserted else { return nil }
      return field
    }
  }

  private static func parse(_ expression: String) -> SnippetField? {
    let components = expression.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    let declaration = components.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let declarationParts = declaration.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      .map(String.init)
    guard let first = declarationParts.first,
          !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    let name = declarationParts[0].trimmingCharacters(in: .whitespacesAndNewlines)
    let type = declarationParts.count > 1
      ? declarationParts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : "text"

    switch type {
    case "textarea":
      return SnippetField(name: name, kind: .textArea, defaultValue: components.dropFirst().first ?? "")
    case "checkbox":
      return SnippetField(name: name, kind: .checkbox, defaultValue: components.dropFirst().first ?? "false")
    case "date":
      let value = components.dropFirst().first ?? LocalISODate.string(from: Date())
      return SnippetField(name: name, kind: .date, defaultValue: value)
    case "select":
      var seen = Set<String>()
      let options = Array(components.dropFirst()).filter { !$0.isEmpty && seen.insert($0).inserted }
      return SnippetField(name: name, kind: .select(options), defaultValue: options.first ?? "")
    default:
      return SnippetField(name: name, kind: .text, defaultValue: components.dropFirst().first ?? "")
    }
  }
}

@Observable
final class SnippetStore {
  static let shared = SnippetStore()

  private(set) var snippets: [Snippet]
  private let defaults: UserDefaults
  private let key = "snippets.items"

  init(defaults: UserDefaults = Defaults.Keys.preferencesSuite) {
    self.defaults = defaults
    snippets = defaults.decodeJSON([Snippet].self, forKey: key) ?? []
  }

  func save(_ snippet: Snippet) {
    let normalized = Snippet(
      id: snippet.id,
      name: snippet.name.trimmingCharacters(in: .whitespacesAndNewlines),
      content: snippet.content
    )
    if let index = snippets.firstIndex(where: { $0.id == normalized.id }) {
      snippets[index] = normalized
    } else {
      snippets.append(normalized)
    }
    persist()
  }

  func delete(ids: Set<UUID>) {
    snippets.removeAll { ids.contains($0.id) }
    persist()
  }

  func snippet(id: UUID) -> Snippet? {
    snippets.first { $0.id == id }
  }

  func search(_ query: String) -> [Snippet] {
    let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
    guard !terms.isEmpty else { return snippets }
    return snippets.filter { snippet in
      let searchable = "\(snippet.name) \(snippet.content)".lowercased()
      return terms.allSatisfy(searchable.contains)
    }
  }

  private func persist() {
    defaults.setJSON(snippets, forKey: key)
    MenuBarStudio.notifySourcesChanged()
  }
}
