import AppKit
import XCTest
@testable import Maccy

final class ScriptConsoleTests: XCTestCase {
  @MainActor
  func testOpeningConsoleCancelsPendingSnippetInsertion() async throws {
    XCTAssertTrue(AppDelegate.isTesting)
    Clipboard.shared.stop()
    Clipboard.shared.clearHooks()
    let started = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    let command = ScriptCommand(name: UUID().uuidString, executable: "/bin/sh", arguments: [
      "-c", "printf started > \"$1\"; sleep 0.3; printf late", "fixture", started.path
    ])
    let snippet = Snippet(name: "Pending fixture", content: "{{script:\(command.name)}}")
    ScriptCommandStore.shared.save(command)
    SnippetStore.shared.save(snippet)
    defer {
      AppState.shared.cancelSnippetPreparation()
      ScriptCommandStore.shared.delete(ids: [command.id])
      SnippetStore.shared.delete(ids: [snippet.id])
      try? FileManager.default.removeItem(at: started)
      Clipboard.applicationPasteboard.clearContents()
    }
    Clipboard.shared.copyInMaccy("keep")
    AppState.shared.openSnippet(id: snippet.id)
    try await wait { FileManager.default.fileExists(atPath: started.path) }
    let controller = AppState.shared.openScriptConsole(ScriptCommand(name: "New console", executable: "/bin/cat"))
    defer { controller.close() }
    try await Task.sleep(for: .seconds(1))
    XCTAssertEqual(Clipboard.applicationPasteboard.string(forType: .string), "keep")
    XCTAssertEqual(controller.session.state, .running)
  }

  @MainActor
  func testNativeInputEditorAndReturnSubmitOneLiteralLine() async throws {
    XCTAssertTrue(AppDelegate.isTesting)
    let session = ScriptConsoleSession(command: ScriptCommand(name: "Native input", executable: "/bin/cat"), timeout: 3)
    let controller = ScriptConsoleWindowController(session: session) {}
    let window = try XCTUnwrap(controller.window)
    defer { controller.close(); session.stop() }
    session.start()
    window.makeKeyAndOrderFront(nil)
    let content = try XCTUnwrap(window.contentView)
    try await wait {
      content.layoutSubtreeIfNeeded()
      return self.editableFields(in: content).contains { $0.isEnabled }
    }
    let field = try XCTUnwrap(editableFields(in: content).first)
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor() as? TestingClipboardFieldEditor)
    XCTAssertTrue(window.firstResponder === editor)
    let text = "literal 👋 | $(not-a-command)"
    editor.insertText(text, replacementRange: NSRange(location: 0, length: 0))
    try await wait { session.inputText == text }
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: false, keyCode: 36
    ))
    editor.keyDown(with: event)
    try await wait { session.log == text + "\n" }
    XCTAssertEqual(session.inputText, "")
    session.sendEOF()
    try await wait { session.state == .completed }
  }

  @MainActor
  func testQuickSearchScriptActionOpensAnInteractiveConsole() async throws {
    XCTAssertTrue(AppDelegate.isTesting)
    let command = ScriptCommand(name: UUID().uuidString, executable: "/bin/cat")
    ScriptCommandStore.shared.save(command)
    defer { ScriptCommandStore.shared.delete(ids: [command.id]) }
    let result = QuickSearchResult(category: .script, title: "Synthetic console", subtitle: "", icon: nil,
                                   action: .script(command.id))
    result.perform()
    let controller = try XCTUnwrap(NSApp.windows.compactMap { $0.windowController as? ScriptConsoleWindowController }
      .first { $0.session.command.id == command.id })
    defer { controller.close() }
    XCTAssertTrue(controller.window?.isVisible == true)
    controller.session.inputText = "from Quick Search 👋"
    controller.session.sendLine()
    controller.session.sendEOF()
    try await wait { controller.session.state == .completed }
    XCTAssertEqual(controller.session.log, "from Quick Search 👋\n")
    XCTAssertFalse(controller.session.canSend)
  }

  func testStreamingUTF8PreservesEverySplitIncludingInvalidBytes() {
    let samples = [Data("👩🏽‍💻 Café\n👋 Привет\n".utf8), Data(0...255),
                   Data([0xF0, 0x80, 0xC2, 0x80, 0xF4, 0x90, 0xBF, 0xBF, 0xE2])]
    for bytes in samples {
      for width in [1, 2, 3, 4, 7, 16] {
        var decoder = ConsoleUTF8Decoder()
        var rendered = ""
        for index in stride(from: 0, to: bytes.count, by: width) {
          rendered += decoder.append(bytes.subdata(in: index..<min(index + width, bytes.count)))
        }
        rendered += decoder.finish()
        XCTAssertEqual(rendered, String(decoding: bytes, as: UTF8.self), "chunk width \(width)")
        XCTAssertEqual(decoder.finish(), "")
      }
    }
  }

  @MainActor
  func testConsoleCanSendMultipleLinesAndKeepLogsAfterExit() async throws {
    let finished = expectation(description: "Console finished")
    let session = ScriptConsoleSession(
      command: ScriptCommand(name: "Synthetic console", executable: "/bin/sh", arguments: [
        "-c", "printf 'ready> '; IFS= read -r first; printf '[%s]> ' \"$first\"; IFS= read -r second; printf '[%s]' \"$second\""
      ]), timeout: 3,
      onCompletion: { value in
        if case .failure(let error) = value { XCTFail(error.localizedDescription) }
        finished.fulfill()
      }
    )
    session.start()
    defer { session.stop() }
    try await wait { session.log == "ready> " }
    XCTAssertTrue(session.canSend)
    session.inputText = "literal 👋 | $(not-a-command)"
    session.sendLine()
    try await wait { session.log.contains("]> ") && session.canSend }
    XCTAssertEqual(session.inputText, "")
    session.inputText = ""
    session.sendLine()
    await fulfillment(of: [finished], timeout: 2)
    XCTAssertEqual(session.log, "ready> [literal 👋 | $(not-a-command)]> []")
    XCTAssertEqual(session.state, .completed)
    XCTAssertFalse(session.canSend)
    session.start()
    XCTAssertEqual(session.state, .completed, "Finished sessions must not accidentally execute twice")
  }

  @MainActor
  func testConsoleEOFAndStopCompleteOnceAndDisableInput() async throws {
    for stop in [false, true] {
      let finished = expectation(description: "Settled once")
      finished.assertForOverFulfill = true
      let session = ScriptConsoleSession(
        command: ScriptCommand(name: "Synthetic cat", executable: "/bin/cat"), timeout: 3,
        onCompletion: { value in
          if stop {
            if case .failure(let error) = value { XCTAssertTrue(error is CancellationError) }
            else { XCTFail("Expected cancellation") }
          } else {
            XCTAssertEqual(try? value.get(), "line\n")
          }
          finished.fulfill()
        }
      )
      session.start()
      session.inputText = "line"
      session.sendLine()
      if stop { session.stop(); session.stop() } else { session.sendEOF(); session.sendEOF() }
      await fulfillment(of: [finished], timeout: 2)
      XCTAssertFalse(session.canSend)
      XCTAssertFalse(session.inputOpen)
      XCTAssertEqual(session.state, stop ? .stopped : .completed)
    }
  }

  @MainActor
  func testConsoleFailureKeepsStderrAndRejectsOversizedInput() async throws {
    let failed = expectation(description: "Error displayed")
    let session = ScriptConsoleSession(
      command: ScriptCommand(name: "Failure", executable: "/bin/sh", arguments: ["-c", "printf error >&2; exit 7"]),
      timeout: 3, onCompletion: { _ in failed.fulfill() }
    )
    session.start()
    await fulfillment(of: [failed], timeout: 2)
    XCTAssertEqual(session.log, "error")
    XCTAssertEqual(session.state, .failed("error"))
    XCTAssertFalse(session.canSend)

    let waiting = ScriptConsoleSession(command: ScriptCommand(name: "Cat", executable: "/bin/cat"), timeout: 3)
    waiting.start()
    defer { waiting.stop() }
    waiting.inputText = String(repeating: "👋", count: 16_384)
    waiting.sendLine()
    XCTAssertNotNil(waiting.inputError)
    XCTAssertFalse(waiting.isSending)
    XCTAssertTrue(waiting.canSend)
    XCTAssertEqual(waiting.inputText.utf8.count, 65_536)
  }

  @MainActor
  func testConsoleWindowHasVisibleInputAndLogAndClosingCancelsExecution() async throws {
    XCTAssertTrue(AppDelegate.isTesting)
    let cancelled = expectation(description: "Window closing cancels")
    let session = ScriptConsoleSession(
      command: ScriptCommand(name: "Synthetic window", executable: "/bin/cat"), timeout: 3,
      onCompletion: { result in
        if case .failure(let error) = result { XCTAssertTrue(error is CancellationError) }
        else { XCTFail("Expected cancellation") }
        cancelled.fulfill()
      }
    )
    var closes = 0
    let controller = ScriptConsoleWindowController(session: session) { closes += 1 }
    let window = try XCTUnwrap(controller.window)
    defer { controller.close(); session.stop() }
    window.orderFrontRegardless()
    session.start()
    let content = try XCTUnwrap(window.contentView)
    try await wait {
      content.layoutSubtreeIfNeeded()
      return !self.editableFields(in: content).isEmpty
    }
    XCTAssertGreaterThanOrEqual(content.bounds.width, 640)
    XCTAssertGreaterThanOrEqual(content.bounds.height, 400)
    for field in editableFields(in: content) {
      XCTAssertFalse(field.convert(field.bounds, to: content).intersection(content.bounds).isEmpty)
    }
    let editor = window.delegate?.windowWillReturnFieldEditor?(window, to: editableFields(in: content).first)
    XCTAssertTrue(editor is TestingClipboardFieldEditor)
    let logView = try XCTUnwrap(logViews(in: content).first)
    XCTAssertTrue(logView is TestingClipboardFieldEditor)
    logView.string = "synthetic log"
    logView.setSelectedRange(NSRange(location: 0, length: 9))
    defer { Clipboard.applicationPasteboard.clearContents() }
    logView.copy(nil)
    XCTAssertEqual(Clipboard.applicationPasteboard.string(forType: .string), "synthetic")
    controller.close()
    await fulfillment(of: [cancelled], timeout: 2)
    XCTAssertEqual(session.state, .stopped)
    XCTAssertEqual(closes, 1)
  }

  @MainActor
  private func wait(for predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(predicate(), "Console state did not become ready")
  }

  @MainActor
  private func editableFields(in view: NSView) -> [NSTextField] {
    let own = (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil }.map { [$0] } ?? []
    return own + view.subviews.flatMap { editableFields(in: $0) }
  }

  @MainActor
  private func logViews(in view: NSView) -> [NSTextView] {
    let own = (view as? NSTextView).flatMap { !$0.isEditable ? $0 : nil }.map { [$0] } ?? []
    return own + view.subviews.flatMap { logViews(in: $0) }
  }
}
