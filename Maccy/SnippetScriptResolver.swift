import Foundation

/// Resolves only explicitly configured commands, before any command is started.
enum SnippetScriptResolver {
  enum ResolutionError: LocalizedError, Equatable {
    case missingCommand(String)

    var errorDescription: String? {
      switch self {
      case .missingCommand(let name):
        return String(localized: "Script Command not found: \(name)")
      }
    }
  }

  static func outputs(
    for template: SnippetTemplate,
    commands: [ScriptCommand],
    run: (ScriptCommand) async throws -> String = { command in
      try await ProcessRunner.output(
        executable: URL(fileURLWithPath: command.executable), arguments: command.arguments
      )
    }
  ) async throws -> [String: String] {
    try Task.checkCancellation()
    var resolvedNames = [String: ScriptCommand]()
    let references = try template.scriptCommandNames.map { name in
      if let command = resolvedNames[name] { return (name: name, command: command) }
      guard !name.isEmpty else { throw ResolutionError.missingCommand(name) }
      guard let command = commands.first(where: {
        $0.name.caseInsensitiveCompare(name) == .orderedSame
          || $0.displayTitle.caseInsensitiveCompare(name) == .orderedSame
      }) else { throw ResolutionError.missingCommand(name) }
      resolvedNames[name] = command
      return (name: name, command: command)
    }
    var outputByCommand = [UUID: String]()
    var outputs = [String: String]()
    for reference in references {
      try Task.checkCancellation()
      let command = reference.command
      if let cached = outputByCommand[command.id] {
        outputs[reference.name] = cached
      } else {
        let output = try await run(command).trimmingCharacters(in: .newlines)
        try Task.checkCancellation()
        outputByCommand[command.id] = output
        outputs[reference.name] = output
      }
    }
    return outputs
  }
}
