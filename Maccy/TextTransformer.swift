import AppKit
import Foundation
import Defaults

enum TextTransformer {
  enum Failure: LocalizedError {
    case unavailable, emptyOutput, sourceChanged, historyCapacity

    var errorDescription: String? {
      switch self {
      case .unavailable: return String(localized: "This script is not enabled as a text transformer.")
      case .emptyOutput: return String(localized: "The transformer returned no text. History was not changed.")
      case .sourceChanged: return String(localized: "The original history entry changed or was removed.")
      case .historyCapacity: return String(localized: "Increase history size to keep both the original and transformed text.")
      }
    }
  }

  static func transform(_ text: String, using command: ScriptCommand) async throws -> String {
    guard command.isTextTransformer else { throw Failure.unavailable }
    let result = try await ProcessRunner.transform(
      executable: URL(fileURLWithPath: command.executable), arguments: command.arguments,
      input: Data(text.utf8)
    )
    // Preserve whitespace/newlines exactly, but never create an unusable empty entry.
    guard !result.isEmpty else { throw Failure.emptyOutput }
    try Task.checkCancellation()
    return result
  }

  @MainActor
  static func apply(
    _ command: ScriptCommand, to source: HistoryItem, in history: History
  ) async throws -> HistoryItemDecorator {
    guard !source.isDeleted, history.all.contains(where: { $0.item === source }),
          let input = source.forceInsertText else { throw Failure.sourceChanged }
    guard source.pin != nil || Defaults[.size] >= 2 else { throw Failure.historyCapacity }
    let result = try await transform(input, using: command)
    try Task.checkCancellation()
    guard !source.isDeleted, source.forceInsertText == input,
          history.all.contains(where: { $0.item === source }) else { throw Failure.sourceChanged }
    return try await history.addTransformedText(result, preserving: source)
  }
}
