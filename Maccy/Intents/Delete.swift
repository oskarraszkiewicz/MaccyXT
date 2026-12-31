import AppIntents

struct Delete: AppIntent, CustomIntentMigratedAppIntent {
  static let intentClassName = "DeleteIntent"

  static var title: LocalizedStringResource = "Delete Item from Clipboard History"
  static var description = IntentDescription("Deletes an item from MaccyXT clipboard history.")

  @Parameter(title: "Number", default: 1)
  var number: Int

  static var parameterSummary: some ParameterSummary {
    Summary("Delete \(\.$number) Item from Clipboard History")
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    let item = try AppIntentError.item(number: number, in: AppState.shared.history.items)
    AppState.shared.history.delete(item)

    return .result()
  }
}
