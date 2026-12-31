import AppKit
import Defaults
import SwiftUI
import XCTest
@testable import Maccy

final class CurrencyPickerTests: XCTestCase {
  private let options = [
    CurrencyOption(code: "EUR", name: "Euro"),
    CurrencyOption(code: "PLN", name: "złoty polski"),
    CurrencyOption(code: "USD", name: "US Dollar"),
    CurrencyOption(code: "UYU", name: "Uruguayan Peso")
  ]

  func testAvailableCurrenciesHaveUniqueCodesAndLocalizedNames() {
    let available = CurrencyOption.available(locale: Locale(identifier: "en_US"))
    XCTAssertEqual(Set(available.map(\.code)).count, available.count)
    XCTAssertEqual(available.map(\.code), available.map(\.code).sorted())
    XCTAssertTrue(available.allSatisfy { !$0.name.isEmpty })
    XCTAssertEqual(available.first { $0.code == "USD" }?.name, "US Dollar")
    XCTAssertNotNil(available.first { $0.code == "PLN" })
    XCTAssertNotNil(available.first { $0.code == "EUR" })
  }

  func testSearchMatchesCodesNamesAndDiacritics() {
    XCTAssertEqual(CurrencyOption.matching("usd", in: options).map(\.code), ["USD"])
    XCTAssertEqual(CurrencyOption.matching(" dollar ", in: options).map(\.code), ["USD"])
    XCTAssertEqual(CurrencyOption.matching("złoty", in: options).map(\.code), ["PLN"])
    XCTAssertEqual(CurrencyOption.matching("POLSKI", in: options).map(\.code), ["PLN"])
    XCTAssertEqual(CurrencyOption.matching("", in: options), options)
    XCTAssertTrue(CurrencyOption.matching("not a currency", in: options).isEmpty)
    let accented = [CurrencyOption(code: "ABC", name: "Café")]
    XCTAssertEqual(CurrencyOption.matching("cafe", in: accented), accented)
  }

  func testSearchPrioritizesCodeMatchesOverNames() {
    let options = [
      CurrencyOption(code: "ABC", name: "USD token"),
      CurrencyOption(code: "USD", name: "Dollar")
    ]
    XCTAssertEqual(CurrencyOption.matching("usd", in: options).map(\.code), ["USD", "ABC"])
    XCTAssertEqual(CurrencyOption.matching("us", in: options).map(\.code), ["USD", "ABC"])
  }

  func testCommitsRowsAndCustomInputWithoutTruncation() {
    XCTAssertEqual(CurrencyOption.committedValue("USD – US Dollar", in: options), "USD")
    XCTAssertEqual(CurrencyOption.committedValue(" pln\n", in: options), "PLN")
    XCTAssertEqual(CurrencyOption.committedValue("xbt", in: options), "XBT")
    XCTAssertEqual(CurrencyOption.committedValue("custom value", in: options), "CUSTOM VALUE")
    XCTAssertNil(CurrencyOption.committedValue(" \n", in: options))
  }

  @MainActor
  func testTypingFiltersWithoutChangingPreferenceAndSelectionSavesCode() throws {
    var selection = "EUR"
    let binding = Binding(get: { selection }, set: { selection = $0 })
    let coordinator = CurrencyPicker.Coordinator(selection: binding, options: options)
    let comboBox = makeComboBox(coordinator)
    coordinator.update(selection: binding, comboBox: comboBox)
    coordinator.controlTextDidBeginEditing(notification(comboBox))
    comboBox.stringValue = "dollar"
    coordinator.controlTextDidChange(notification(comboBox))
    XCTAssertEqual(selection, "EUR")
    XCTAssertEqual(coordinator.matches.map(\.code), ["USD"])
    XCTAssertEqual(coordinator.numberOfItems(in: comboBox), 1)
    XCTAssertEqual(coordinator.comboBox(comboBox, objectValueForItemAt: 0) as? String, "USD – US Dollar")
    XCTAssertNil(coordinator.comboBox(comboBox, objectValueForItemAt: 99))
    comboBox.selectItem(at: 0)
    coordinator.comboBoxSelectionDidChange(notification(comboBox))
    XCTAssertEqual(selection, "USD")
    XCTAssertEqual(comboBox.stringValue, "USD")
    coordinator.controlTextDidEndEditing(notification(comboBox))
    XCTAssertEqual(selection, "USD")
    XCTAssertEqual(coordinator.matches, options)
  }

  @MainActor
  func testSelectionUpdatesActiveFieldEditorAndDoesNotSaveTheSearchText() throws {
    var selection = "EUR"
    let binding = Binding(get: { selection }, set: { selection = $0 })
    let coordinator = CurrencyPicker.Coordinator(selection: binding, options: options)
    let comboBox = makeComboBox(coordinator)
    comboBox.frame = NSRect(x: 10, y: 10, width: 300, height: 26)
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 60),
                        styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
    defer { panel.close() }
    panel.contentView?.addSubview(comboBox)
    coordinator.update(selection: binding, comboBox: comboBox)
    XCTAssertTrue(panel.makeFirstResponder(comboBox))
    let editor = try XCTUnwrap(comboBox.currentEditor() as? NSTextView)
    editor.insertText("dollar", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    XCTAssertEqual(selection, "EUR")
    XCTAssertEqual(coordinator.matches.map(\.code), ["USD"])
    comboBox.selectItem(at: 0)
    coordinator.comboBoxSelectionDidChange(notification(comboBox))
    XCTAssertEqual(selection, "USD")
    XCTAssertEqual(editor.string, "USD")
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 0))
    XCTAssertTrue(panel.makeFirstResponder(nil))
    XCTAssertEqual(selection, "USD")
  }

  @MainActor
  func testCustomValuePersistsAndEmptyInputPreservesPreviousValue() throws {
    let suiteName = "CurrencyPickerTests.\(UUID().uuidString)"
    let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { suite.removePersistentDomain(forName: suiteName) }
    let key = Defaults.Key<String>("defaultCurrency", default: "USD", suite: suite)
    let binding = Binding(get: { Defaults[key] }, set: { Defaults[key] = $0 })
    let coordinator = CurrencyPicker.Coordinator(selection: binding, options: options)
    let comboBox = makeComboBox(coordinator)
    comboBox.stringValue = " xbt "
    coordinator.controlTextDidEndEditing(notification(comboBox))
    XCTAssertEqual(Defaults[key], "XBT")
    XCTAssertEqual(suite.string(forKey: "defaultCurrency"), "XBT")
    comboBox.stringValue = " "
    coordinator.controlTextDidEndEditing(notification(comboBox))
    XCTAssertEqual(Defaults[key], "XBT")
    XCTAssertEqual(comboBox.stringValue, "XBT")
  }

  @MainActor
  func testReturnSavesAndEscapeRestoresWithoutSavingSearch() {
    var selection = "USD"
    let binding = Binding(get: { selection }, set: { selection = $0 })
    let coordinator = CurrencyPicker.Coordinator(selection: binding, options: options)
    let comboBox = makeComboBox(coordinator)
    let editor = NSTextView()
    comboBox.stringValue = "pln"
    _ = coordinator.control(comboBox, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(selection, "PLN")
    comboBox.stringValue = "dollar"
    _ = coordinator.control(comboBox, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
    coordinator.controlTextDidEndEditing(notification(comboBox))
    XCTAssertEqual(selection, "PLN")
    XCTAssertEqual(comboBox.stringValue, "PLN")
  }

  @MainActor
  func testOpeningSavedCurrencyShowsAllOptionsAndUpdatesDoNotClobberEditing() {
    var selection = "USD"
    let binding = Binding(get: { selection }, set: { selection = $0 })
    let coordinator = CurrencyPicker.Coordinator(selection: binding, options: options)
    let comboBox = makeComboBox(coordinator)
    coordinator.update(selection: binding, comboBox: comboBox)
    coordinator.comboBoxWillPopUp(notification(comboBox))
    XCTAssertEqual(coordinator.matches, options)
    coordinator.controlTextDidBeginEditing(notification(comboBox))
    comboBox.stringValue = "dollar"
    coordinator.controlTextDidChange(notification(comboBox))
    coordinator.update(selection: binding, comboBox: comboBox)
    XCTAssertEqual(comboBox.stringValue, "dollar")
    XCTAssertEqual(selection, "USD")
  }

  @MainActor
  private func makeComboBox(_ coordinator: CurrencyPicker.Coordinator) -> NSComboBox {
    let comboBox = NSComboBox()
    comboBox.usesDataSource = true
    comboBox.delegate = coordinator
    comboBox.dataSource = coordinator
    return comboBox
  }

  private func notification(_ comboBox: NSComboBox) -> Notification {
    Notification(name: NSControl.textDidChangeNotification, object: comboBox)
  }
}
