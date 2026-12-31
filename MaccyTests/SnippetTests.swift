import AppKit
import SwiftUI
import XCTest
@testable import Maccy

final class SnippetTests: XCTestCase {
  func testDateFieldsDefaultToLocalTodayWithoutChangingExplicitValues() throws {
    let before = Date()
    let fields = SnippetTemplate("{{start:date}} {{end:date|2024-02-29}}").fields
    let today = try XCTUnwrap(LocalISODate.parse(try XCTUnwrap(fields.first?.defaultValue)))
    XCTAssertTrue(Calendar.current.isDate(today, inSameDayAs: before) || Calendar.current.isDateInToday(today))
    XCTAssertEqual(fields.last?.defaultValue, "2024-02-29")
  }

  @MainActor
  func testSettingsRowsStayCompactWithLongNamesAndMultilineContent() {
    let snippets = [
      Snippet(name: "Synthetic snippet", content: "Hello {{name}}"),
      Snippet(name: String(repeating: "Long name 👋 ", count: 100),
              content: String(repeating: "Long preview {{clipboard}}\n", count: 100))
    ]
    for snippet in snippets {
      for width: CGFloat in [300, 640, 1_000] {
        let view = NSHostingView(rootView: SnippetSettingsRow(snippet: snippet).frame(width: width))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.fittingSize.width, width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(view.fittingSize.height, 36)
        XCTAssertLessThanOrEqual(view.fittingSize.height, 80)
      }
    }
  }

  @MainActor
  func testSettingsPaneFillsAvailableWidthAndCappedViewportHeight() throws {
    let suite = "MaccyTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SnippetStore(defaults: defaults)
    let width: CGFloat = 620
    for count in [0, 20] {
      if count > 0 {
        for index in 0..<count {
          store.save(Snippet(name: "Synthetic \(index)", content: "Hello {{name}}\nSecond line"))
        }
      }
      // The pane has no fixed minimum width; it fills the preferences window and
      // never grows past the viewport height available above the toolbar.
      for availableHeight: CGFloat in [440, 300] {
        let view = NSHostingView(
          rootView: SnippetsSettingsPane(store: store)
            .environment(\.preferencesHeight, availableHeight)
            .frame(width: width)
        )
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.fittingSize.width, width, accuracy: 1)
        XCTAssertEqual(view.fittingSize.height, min(440, availableHeight), accuracy: 1)
      }
      XCTAssertEqual(store.snippets.count, count)
    }
  }

  func testScriptResolverRunsOneCommandOnceAcrossAliasesAndCaseVariants() async throws {
    let command = ScriptCommand(name: "Echo", executable: "/bin/echo", alias: "Greeting")
    let template = SnippetTemplate("{{script:Echo}} {{SCRIPT: echo}} {{script:Greeting}} {{clipboard}} {{name|Friend}}")
    var executions = 0
    let outputs = try await SnippetScriptResolver.outputs(for: template, commands: [command]) { received in
      XCTAssertEqual(received.id, command.id)
      executions += 1
      return "👋\n\n"
    }
    XCTAssertEqual(executions, 1)
    XCTAssertEqual(template.render(values: [:], clipboard: "copied", scriptOutputs: outputs),
                   "👋 👋 👋 copied Friend")
  }

  func testMissingScriptIsReportedBeforeAnyCommandRuns() async {
    let command = ScriptCommand(name: "Known", executable: "/bin/echo")
    var executions = 0
    do {
      _ = try await SnippetScriptResolver.outputs(
        for: SnippetTemplate("{{script:Known}} {{script:Missing}}"), commands: [command]
      ) { _ in executions += 1; return "unexpected" }
      XCTFail("Missing scripts must not silently become empty text")
    } catch {
      XCTAssertEqual(error as? SnippetScriptResolver.ResolutionError, .missingCommand("Missing"))
    }
    XCTAssertEqual(executions, 0)
  }

  func testEmptyScriptNameDoesNotRunAnUnnamedCommand() async {
    var executions = 0
    do {
      _ = try await SnippetScriptResolver.outputs(
        for: SnippetTemplate("{{script: }}"), commands: [ScriptCommand(name: "", executable: "/bin/echo")]
      ) { _ in executions += 1; return "unexpected" }
      XCTFail("Expected empty-name error")
    } catch {
      XCTAssertEqual(error as? SnippetScriptResolver.ResolutionError, .missingCommand(""))
    }
    XCTAssertEqual(executions, 0)
  }

  func testScriptFailurePropagatesWithoutPartialRenderedOutput() async {
    let command = ScriptCommand(name: "Fail", executable: "/usr/bin/false")
    do {
      _ = try await SnippetScriptResolver.outputs(for: SnippetTemplate("{{script:Fail}}"), commands: [command])
      XCTFail("Expected command error")
    } catch {
      XCTAssertEqual((error as NSError).domain, "Maccy.ScriptCommand")
      XCTAssertEqual((error as NSError).code, 1)
    }
  }

  func testCancellationDiscardsEvenAnUncancellableCommandResult() async {
    let started = expectation(description: "Runner entered")
    let task = Task {
      try await SnippetScriptResolver.outputs(
        for: SnippetTemplate("{{script:Wait}}"), commands: [ScriptCommand(name: "Wait", executable: "/bin/echo")]
      ) { _ in
        started.fulfill()
        try? await Task.sleep(for: .seconds(10))
        return "stale result"
      }
    }
    await fulfillment(of: [started], timeout: 2)
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Cancelled preparation must never publish stale output")
    } catch { XCTAssertTrue(error is CancellationError) }
  }

  func testScriptOutputRendersInDynamicLinks() async throws {
    let template = SnippetTemplate("https://example.invalid/?q={{query}}&version={{script:Version}}")
    let command = ScriptCommand(name: "Version", executable: "/usr/bin/printf", arguments: ["%s\\n", "1.2.3"])
    let outputs = try await SnippetScriptResolver.outputs(for: template, commands: [command])
    XCTAssertEqual(template.render(values: ["query": "test"], clipboard: "", scriptOutputs: outputs),
                   "https://example.invalid/?q=test&version=1.2.3")
  }

  func testSnippetStorePersistsEditsSearchAndDeletion() throws {
    let suite = "SnippetTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SnippetStore(defaults: defaults)
    var snippet = Snippet(name: "  Greeting  ", content: "Hello 👋 {{name|Friend}}")
    store.save(snippet)
    XCTAssertEqual(store.snippets[0].name, "Greeting")
    XCTAssertEqual(store.search("GREETING friend").map(\.id), [snippet.id])
    snippet.content = "Updated {{clipboard}}"
    store.save(snippet)
    let restored = SnippetStore(defaults: defaults)
    XCTAssertEqual(restored.snippets.count, 1)
    XCTAssertEqual(restored.snippet(id: snippet.id)?.content, snippet.content)
    restored.delete(ids: [snippet.id])
    XCTAssertTrue(SnippetStore(defaults: defaults).snippets.isEmpty)
  }

  @MainActor
  func testConfiguredScriptSnippetReachesPrivatePasteboardThroughAppState() async throws {
    XCTAssertTrue(AppDelegate.isTesting)
    Clipboard.shared.stop()
    Clipboard.shared.clearHooks()
    let command = ScriptCommand(name: UUID().uuidString, executable: "/usr/bin/printf", arguments: ["%s\\n", "script 👋"])
    let snippet = Snippet(name: "Synthetic integration", content: "{{script:\(command.name)}} / {{clipboard}}")
    ScriptCommandStore.shared.save(command)
    SnippetStore.shared.save(snippet)
    defer {
      AppState.shared.cancelSnippetPreparation()
      ScriptCommandStore.shared.delete(ids: [command.id])
      SnippetStore.shared.delete(ids: [snippet.id])
      Clipboard.applicationPasteboard.clearContents()
    }
    Clipboard.shared.copyInMaccy("clipboard 👋")
    AppState.shared.openSnippet(id: snippet.id)
    let expected = "script 👋 / clipboard 👋"
    let deadline = ContinuousClock.now + .seconds(3)
    while Clipboard.applicationPasteboard.string(forType: .string) != expected, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(Clipboard.applicationPasteboard.string(forType: .string), expected)
  }

  func testFieldTypeWhitespaceAndDuplicateChoices() {
    let template = SnippetTemplate("{{ notes : textarea |Details}} {{status: select |New|Done|New}}")
    XCTAssertEqual(template.fields.map(\.name), ["notes", "status"])
    XCTAssertEqual(template.fields[0].kind, .textArea)
    XCTAssertEqual(template.fields[1].kind, .select(["New", "Done"]))
    XCTAssertEqual(template.render(values: [:], clipboard: ""), "Details New")
  }

  func testClipboardWhitespaceAndDeclarationsRemainDynamic() {
    for placeholder in ["{{clipboard}}", "{{ clipboard }}", "{{\nclipboard\t}}", "{{clipboard:text|fallback}}"] {
      let template = SnippetTemplate("before " + placeholder + " after")
      XCTAssertTrue(template.isDynamic, placeholder)
      XCTAssertTrue(template.fields.isEmpty, placeholder)
      XCTAssertEqual(template.render(values: [:], clipboard: "copied"), "before copied after")
    }
  }

  func testUnicodeRenderingPreservesSourceAndDoesNotReparseValues() {
    let source = "👩🏽‍💻 {{name}} / Cafe\u{301} {{clipboard}} / {{script: build}} / {{:}} {{name}}"
    let template = SnippetTemplate(source)
    XCTAssertEqual(template.fields.map(\.name), ["name"])
    XCTAssertEqual(template.scriptCommandNames, ["build"])
    XCTAssertEqual(template.render(values: ["name": "{{literal}}"], clipboard: "🤖", scriptOutputs: ["build": "done"]),
                   "👩🏽‍💻 {{literal}} / Cafe\u{301} 🤖 / done / {{:}} {{literal}}")
    XCTAssertEqual(template.source, source)
    XCTAssertEqual(template.render(values: [:], clipboard: ""), "👩🏽‍💻  / Cafe\u{301}  /  / {{:}} ")
  }

  @MainActor
  func testInsertionWindowDoesNotCollapseItsFormAndPreview() async throws {
    let controller = SnippetInsertionWindowController(
      snippet: Snippet(name: "test", content: "Hello {{name}}\n{{notes:textarea|Sample notes}}"),
      clipboard: "synthetic clipboard",
      targetApplication: nil,
      onClose: {}
    )
    let window = try XCTUnwrap(controller.window)
    defer { controller.close() }
    let content = try await preparedContent(of: window)
    XCTAssertGreaterThanOrEqual(content.fittingSize.height, 350)
    XCTAssertGreaterThanOrEqual(content.bounds.height, 350)
    let fields = editableFields(in: content)
    XCTAssertFalse(fields.isEmpty)
    for field in fields {
      XCTAssertGreaterThan(field.frame.height, 10)
      let rectangle = field.convert(field.bounds, to: content)
      XCTAssertFalse(rectangle.intersection(content.bounds).isEmpty)
    }
  }

  @MainActor
  func testDynamicLinkUsesTheSameNonCollapsedInputForm() async throws {
    let controller = DynamicLinkWindowController(
      title: "Synthetic link", template: SnippetTemplate("https://example.com/?q={{query}}"),
      clipboard: "", onClose: {}
    )
    defer { controller.close() }
    let content = try await preparedContent(of: XCTUnwrap(controller.window))
    XCTAssertGreaterThanOrEqual(content.bounds.height, 350)
    XCTAssertFalse(editableFields(in: content).isEmpty)
  }

  @MainActor
  func testInsertionControllerRetainsTargetAndCopiesRenderedTextInTesting() throws {
    XCTAssertTrue(AppDelegate.isTesting)
    Clipboard.shared.stop()
    Clipboard.shared.clearHooks()
    let board = Clipboard.applicationPasteboard
    board.clearContents()
    defer { board.clearContents() }
    let target = NSRunningApplication.current
    let controller = SnippetInsertionWindowController(
      snippet: Snippet(name: "test", content: "Hello {{name}}"),
      clipboard: "synthetic", targetApplication: target, onClose: {}
    )
    XCTAssertTrue(controller.targetApplication === target)
    controller.insert("Hello 👋")
    XCTAssertEqual(board.string(forType: .string), "Hello 👋")
  }

  @MainActor
  private func preparedContent(of window: NSWindow) async throws -> NSView {
    // Use the normal window appearance lifecycle. An offscreen hosting view
    // can still have a zero fitting size after a single Task.yield().
    window.orderFrontRegardless()
    let content = try XCTUnwrap(window.contentView)
    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
      content.layoutSubtreeIfNeeded()
      let fields = editableFields(in: content)
      if content.fittingSize.height > 0, !fields.isEmpty,
         fields.allSatisfy({ !$0.convert($0.bounds, to: content).intersection(content.bounds).isEmpty }) {
        break
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    return content
  }

  @MainActor
  private func editableFields(in view: NSView) -> [NSTextField] {
    let own = (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil }.map { [$0] } ?? []
    return own + view.subviews.flatMap { editableFields(in: $0) }
  }

  func testMalformedPlaceholdersArePreservedAsLiteralText() {
    for source in ["{{|default}}", "{{ }}", "{{:}}", "{{:text}}"] {
      let template = SnippetTemplate(source)
      XCTAssertTrue(template.fields.isEmpty, source)
      XCTAssertEqual(template.render(values: [:], clipboard: ""), source)
    }
  }

  func testPlaceholderParsingMatchesPreviousSyntaxOnNestedAndUnicodeInputs() throws {
    let previous = try NSRegularExpression(pattern: #"\{\{\s*([^{}]+?)\s*\}\}"#)
    let values = ["name": "{{literal}}👋", "notes": "typed"]
    let clipboard = "copied 🤖"
    let outputs = ["fixture": "done"]
    var sources = [
      "{{{name}}}", "{{ {{name}} }}", "{{}} {{ }} {{:}} {{|default}}",
      "👩🏽‍💻 {{\nname\t}} Cafe\u{301} {{clipboard}}",
      "{{notes: textarea|Memo}} {{SCRIPT: fixture}} {{name}} {{name|default}}",
      "{{\u{00a0}name\u{2028}}} {{\u{000b}name\u{0085}}}",
      "{{name} {{clipboard}} }}} {{{{script:fixture}}", "{{name}}}{{notes}}",
      "{{\r\n}} {{a{b}} {{unfinished"
    ]
    // Deterministic, small malformed inputs keep the previous regex reference
    // bounded. Large whitespace-only inputs are tested without running it.
    let tokens = ["{{", "}}", "{", "}", "👩🏽‍💻", "\r\n", "a", " ", "|", ":",
                  "clipboard", "SCRIPT:fixture", "notes:textarea|Memo", "name|👋"]
    var seed: UInt64 = 0x51_1F_E7
    for _ in 0..<500 {
      var source = ""
      for _ in 0..<12 {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1
        source += tokens[Int((seed >> 32) % UInt64(tokens.count))]
      }
      sources.append(source)
    }
    for source in sources {
      let matches = previous.matches(in: source, range: NSRange(location: 0, length: (source as NSString).length))
      let expected = NSMutableString(string: source)
      var expectedFields: [SnippetField] = []
      var expectedScripts: [String] = []
      var seen = Set<String>()
      for match in matches {
        let part = SnippetTemplate((source as NSString).substring(with: match.range))
        expectedFields += part.fields.filter { seen.insert($0.name).inserted }
        expectedScripts += part.scriptCommandNames
      }
      for match in matches.reversed() {
        let part = SnippetTemplate((source as NSString).substring(with: match.range))
        expected.replaceCharacters(in: match.range,
                                   with: part.render(values: values, clipboard: clipboard, scriptOutputs: outputs))
      }
      let actual = SnippetTemplate(source)
      XCTAssertEqual(actual.render(values: values, clipboard: clipboard, scriptOutputs: outputs), expected as String, source)
      XCTAssertEqual(actual.fields, expectedFields, source)
      XCTAssertEqual(actual.scriptCommandNames, expectedScripts, source)
    }
  }

  func testLargeMalformedPlaceholdersRemainLiteralAndDoNotHideLaterFields() {
    for count in [10_000, 100_000, 1_000_000] {
      let whitespace = String(repeating: " ", count: count)
      let unclosed = "👋 {{" + whitespace
      let literal = SnippetTemplate(unclosed)
      XCTAssertTrue(literal.fields.isEmpty)
      XCTAssertFalse(literal.isDynamic)
      XCTAssertEqual(literal.render(values: [:], clipboard: ""), unclosed)

      let followedByField = unclosed + "{{name}}"
      let nested = SnippetTemplate(followedByField)
      XCTAssertEqual(nested.fields.map(\.name), ["name"])
      XCTAssertEqual(nested.render(values: ["name": "value"], clipboard: ""), unclosed + "value")

      let closed = "{{" + whitespace + "}}"
      XCTAssertEqual(SnippetTemplate(closed).render(values: [:], clipboard: ""), closed)
    }
  }

  func testParsesUniqueDynamicFieldsInSourceOrder() {
    let template = SnippetTemplate("Hello {{ name }} {{name}} {{note:textarea|Details}}")

    XCTAssertEqual(template.fields.map(\.name), ["name", "note"])
    XCTAssertEqual(template.fields[0].kind, .text)
    XCTAssertEqual(template.fields[1].kind, .textArea)
    XCTAssertEqual(template.fields[1].defaultValue, "Details")
  }

  func testRendersValuesDefaultsAndClipboard() {
    let template = SnippetTemplate("{{greeting|Hello}}, {{name}}! Clipboard: {{clipboard}}")

    XCTAssertEqual(
      template.render(values: ["name": "Maccy"], clipboard: "copied text"),
      "Hello, Maccy! Clipboard: copied text"
    )
  }

  func testClipboardDoesNotCreateAnInputField() {
    let template = SnippetTemplate("Before {{clipboard}} after")

    XCTAssertTrue(template.fields.isEmpty)
  }

  func testParsesSupportedFieldKinds() {
    let template = SnippetTemplate(
      "{{enabled:checkbox|true}} {{due:date|2026-08-23}} {{status:select|New|Done}}"
    )

    XCTAssertEqual(template.fields[0], SnippetField(name: "enabled", kind: .checkbox, defaultValue: "true"))
    XCTAssertEqual(template.fields[1], SnippetField(name: "due", kind: .date, defaultValue: "2026-08-23"))
    XCTAssertEqual(template.fields[2], SnippetField(name: "status", kind: .select(["New", "Done"]), defaultValue: "New"))
  }
}
