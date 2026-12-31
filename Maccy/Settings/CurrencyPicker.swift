import AppKit
import SwiftUI

struct CurrencyOption: Equatable, Sendable {
  let code: String
  let name: String

  var title: String { "\(code) – \(name)" }

  static func available(locale: Locale = .current) -> [CurrencyOption] {
    Locale.commonISOCurrencyCodes.sorted().map { code in
      CurrencyOption(code: code, name: locale.localizedString(forCurrencyCode: code) ?? code)
    }
  }

  static func matching(_ query: String, in options: [CurrencyOption]) -> [CurrencyOption] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return options }
    let matches = options.filter {
      $0.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
    // Exact codes and code prefixes precede matches in the currency name.
    return matches.sorted {
      func rank(_ option: CurrencyOption) -> Int {
        if option.code.caseInsensitiveCompare(query) == .orderedSame { return 0 }
        if option.code.lowercased().hasPrefix(query.lowercased()) { return 1 }
        return 2
      }
      let left = rank($0)
      let right = rank($1)
      return left == right ? $0.code < $1.code : left < right
    }
  }

  static func committedValue(_ input: String, in options: [CurrencyOption]) -> String? {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let option = options.first(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
      return option.code
    }
    return trimmed.uppercased()
  }
}

/// A native editable dropdown. Searching does not change the saved currency
/// until a row is selected, Return is pressed, or editing ends.
struct CurrencyPicker: NSViewRepresentable {
  @Binding var selection: String
  private static let options = CurrencyOption.available()

  func makeCoordinator() -> Coordinator {
    Coordinator(selection: $selection, options: Self.options)
  }

  func makeNSView(context: Context) -> NSComboBox {
    let comboBox = NSComboBox()
    comboBox.isEditable = true
    comboBox.usesDataSource = true
    comboBox.completes = false
    comboBox.hasVerticalScroller = true
    comboBox.numberOfVisibleItems = 10
    comboBox.delegate = context.coordinator
    comboBox.dataSource = context.coordinator
    comboBox.setAccessibilityLabel(NSLocalizedString(
      "DefaultCurrency", tableName: "GeneralSettings", comment: ""
    ))
    comboBox.setContentHuggingPriority(.defaultLow, for: .horizontal)
    comboBox.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    context.coordinator.update(selection: $selection, comboBox: comboBox)
    return comboBox
  }

  func updateNSView(_ comboBox: NSComboBox, context: Context) {
    context.coordinator.update(selection: $selection, comboBox: comboBox)
  }

  static func dismantleNSView(_ comboBox: NSComboBox, coordinator: Coordinator) {
    comboBox.delegate = nil
    comboBox.dataSource = nil
  }

  @MainActor
  final class Coordinator: NSObject, NSComboBoxDataSource, NSComboBoxDelegate {
    private var selection: Binding<String>
    private let options: [CurrencyOption]
    private(set) var matches: [CurrencyOption]
    private var isEditing = false
    private var isUpdating = false

    init(selection: Binding<String>, options: [CurrencyOption]) {
      self.selection = selection
      self.options = options
      matches = options
    }

    func update(selection: Binding<String>, comboBox: NSComboBox) {
      self.selection = selection
      guard !isEditing, comboBox.stringValue != selection.wrappedValue else { return }
      filter("", in: comboBox)
      setText(selection.wrappedValue, in: comboBox)
    }

    func numberOfItems(in comboBox: NSComboBox) -> Int { matches.count }

    func comboBox(_ comboBox: NSComboBox, objectValueForItemAt index: Int) -> Any? {
      guard matches.indices.contains(index) else { return nil }
      return matches[index].title
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
      isEditing = true
    }

    func controlTextDidChange(_ notification: Notification) {
      guard !isUpdating, let comboBox = notification.object as? NSComboBox else { return }
      let text = comboBox.stringValue
      let index = comboBox.indexOfSelectedItem
      // AppKit also sends text changes when it inserts a selected row.
      if matches.indices.contains(index) {
        let option = matches[index]
        if text == option.title || text == option.code {
          if text == option.title { setText(option.code, in: comboBox) }
          return
        }
      }
      filter(text, in: comboBox)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      guard let comboBox = notification.object as? NSComboBox else { return }
      commit(comboBox)
      isEditing = false
      filter("", in: comboBox)
    }

    func comboBoxWillPopUp(_ notification: Notification) {
      guard let comboBox = notification.object as? NSComboBox else { return }
      let query = comboBox.stringValue == selection.wrappedValue ? "" : comboBox.stringValue
      filter(query, in: comboBox)
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
      guard !isUpdating, let comboBox = notification.object as? NSComboBox,
            matches.indices.contains(comboBox.indexOfSelectedItem) else { return }
      let code = matches[comboBox.indexOfSelectedItem].code
      selection.wrappedValue = code
      setText(code, in: comboBox)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard let comboBox = control as? NSComboBox else { return false }
      if command == #selector(NSResponder.insertNewline(_:)) {
        commit(comboBox)
      } else if command == #selector(NSResponder.cancelOperation(_:)) {
        setText(selection.wrappedValue, in: comboBox)
        filter("", in: comboBox)
      }
      return false
    }

    private func commit(_ comboBox: NSComboBox) {
      if let value = CurrencyOption.committedValue(comboBox.stringValue, in: options) {
        selection.wrappedValue = value
      }
      setText(selection.wrappedValue, in: comboBox)
    }

    private func filter(_ query: String, in comboBox: NSComboBox) {
      let results = CurrencyOption.matching(query, in: options)
      guard results != matches else { return }
      // Deselecting a row can clear both the cell and its active field editor.
      let text = comboBox.stringValue
      let editor = comboBox.currentEditor() as? NSTextView
      let range = editor?.selectedRange()
      isUpdating = true
      defer { isUpdating = false }
      if comboBox.indexOfSelectedItem >= 0 {
        comboBox.deselectItem(at: comboBox.indexOfSelectedItem)
      }
      matches = results
      comboBox.reloadData()
      if comboBox.stringValue != text { comboBox.stringValue = text }
      if let editor, let range, NSMaxRange(range) <= text.utf16.count {
        if editor.string != text { editor.string = text }
        editor.setSelectedRange(range)
      }
    }

    private func setText(_ text: String, in comboBox: NSComboBox) {
      isUpdating = true
      defer { isUpdating = false }
      comboBox.stringValue = text
      // Keep the active field editor in sync after choosing a dropdown row.
      if let editor = comboBox.currentEditor() as? NSTextView {
        editor.string = text
        editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
      }
    }
  }
}
