import AppIntents

struct Select: AppIntent, CustomIntentMigratedAppIntent {
  static let intentClassName = "SelectIntent"

  static var title: LocalizedStringResource = "Select Item in Clipboard History"
  static var description = IntentDescription("""
  Selects an item in MaccyXT clipboard history.
  Depending on MaccyXT settings, it might trigger pasting of the selected item.
  """)

  static var parameterSummary: some ParameterSummary {
    Summary("Select \(\.$number) Item in Clipboard History")
  }

  @Parameter(title: "Number", default: 1, requestValueDialog: "What is the number of the item?")
  var number: Int

  @MainActor
  func perform() async throws -> some IntentResult & ReturnsValue<String> {
    let item = try AppIntentError.item(number: number, in: AppState.shared.history.items)
    let value = item.title
    AppState.shared.history.select(item, flags: [])

    return .result(value: value)
  }
}
