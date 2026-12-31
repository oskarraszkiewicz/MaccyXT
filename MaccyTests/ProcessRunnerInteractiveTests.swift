import XCTest
@testable import Maccy

final class ProcessRunnerInteractiveTests: XCTestCase {
  func testTransformerFeedsLargeExactUTF8InputAndSeparatesDiagnostics() async throws {
    let text = String(repeating: "👩🏽‍💻 Cafe\u{301} | $(literal)\n", count: 8_000)
    let result = try await ProcessRunner.transform(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "printf 'diagnostic' >&2; /bin/cat"],
      input: Data(text.utf8), timeout: 5
    )
    XCTAssertEqual(Data(result.utf8), Data(text.utf8))
  }

  func testTransformerReportsNonzeroExitWithoutReturningPartialStdout() async {
    do {
      _ = try await ProcessRunner.transform(
        executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "printf 'partial'; printf 'synthetic error' >&2; exit 7"], input: Data()
      )
      XCTFail("A failing transformer must not return partial stdout")
    } catch {
      XCTAssertEqual((error as NSError).code, 7)
      XCTAssertEqual(error.localizedDescription, "synthetic error")
    }
  }

  func testTransformerCapsBothStreamsAndRejectsInvalidUTF8() async {
    for command in ["printf '123456'", "printf '123456' >&2"] {
      do {
        _ = try await ProcessRunner.transform(
          executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command],
          input: Data(), maximumOutputBytes: 5
        )
        XCTFail("Both streams must count toward the output cap")
      } catch { XCTAssertEqual(error as? ProcessRunner.RunError, .outputLimitExceeded) }
    }
    do {
      _ = try await ProcessRunner.transform(
        executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf '\\377'"], input: Data()
      )
      XCTFail("Binary stdout must not be silently repaired")
    } catch { XCTAssertEqual(error as? ProcessRunner.RunError, .invalidUTF8) }
  }

  func testTransformerEarlyInputClosureStillReturnsSuccessfulFilterOutput() async throws {
    let text = "first\n" + String(repeating: "more\n", count: 30_000)
    let result = try await ProcessRunner.transform(
      executable: URL(fileURLWithPath: "/usr/bin/head"), arguments: ["-n", "1"],
      input: Data(text.utf8), timeout: 3
    )
    XCTAssertEqual(result, "first\n")
  }

  func testTransformerTimeoutAndCancellationWhileChildDoesNotReadInput() async {
    let bytes = Data(repeating: 65, count: 200_000)
    do {
      _ = try await ProcessRunner.transform(
        executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["3"],
        input: bytes, timeout: 0.1
      )
      XCTFail("Expected a timeout under stdin backpressure")
    } catch { XCTAssertEqual(error as? ProcessRunner.RunError, .timedOut) }
    let task = Task {
      try await ProcessRunner.transform(
        executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["3"], input: bytes
      )
    }
    task.cancel()
    do { _ = try await task.value; XCTFail("Expected cancellation") }
    catch { XCTAssertTrue(error is CancellationError) }
  }

  @MainActor
  func testLiveCombinedOutputArrivesBeforeInteractiveInputAndExit() async throws {
    let prompt = expectation(description: "Live stdout and stderr")
    let finished = expectation(description: "Exit after input")
    var received = Data()
    var didPrompt = false
    var didFinish = false
    var result: Result<String, Error>?
    let execution = ProcessRunner.runInteractive(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "printf 'out'; printf ' err> ' >&2; IFS= read -r line; printf '[%s]' \"$line\""],
      timeout: 3,
      onOutput: { data in
        received.append(data)
        if !didPrompt, String(decoding: received, as: UTF8.self).contains("err> ") {
          didPrompt = true
          prompt.fulfill()
        }
      },
      completion: { value in didFinish = true; result = value; finished.fulfill() }
    )
    defer { execution.cancel() }
    await fulfillment(of: [prompt], timeout: 2)
    XCTAssertFalse(didFinish, "The process must be waiting for explicit input, not inherited stdin or EOF")
    try await send(Data("two words 👋 \\literal\n".utf8), to: execution)
    await fulfillment(of: [finished], timeout: 2)
    let expected = "out err> [two words 👋 \\literal]"
    XCTAssertEqual(try XCTUnwrap(result).get(), expected)
    XCTAssertEqual(Data(expected.utf8), received)
  }

  @MainActor
  func testEOFAfterQueuedInputPreservesEveryByteAndOutputEventOrder() async throws {
    let finished = expectation(description: "cat exits on EOF")
    let sent = expectation(description: "Accepted input drained")
    let bytes = Data(String(repeating: "👩🏽‍💻\n", count: 2_000).utf8)
    var received = Data()
    var result: Result<String, Error>?
    let execution = ProcessRunner.runInteractive(
      executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], timeout: 3,
      onOutput: { received.append($0) },
      completion: { result = $0; finished.fulfill() }
    )
    defer { execution.cancel() }
    execution.sendInput(bytes) { value in
      if case .failure(let error) = value { XCTFail(error.localizedDescription) }
      sent.fulfill()
    }
    execution.closeInput()
    await fulfillment(of: [sent, finished], timeout: 3)
    XCTAssertEqual(Data(try XCTUnwrap(result).get().utf8), bytes)
    XCTAssertEqual(received, bytes, "All output events must precede completion")
    do {
      try await send(Data("late".utf8), to: execution)
      XCTFail("Input after EOF must fail")
    } catch { XCTAssertEqual(error as? ProcessRunner.RunError, .inputClosed) }
  }

  @MainActor
  func testClosedChildStdinCannotRaiseSIGPIPEOrAbortItsOutput() async throws {
    let ready = expectation(description: "Child closed stdin")
    let finished = expectation(description: "Child still finishes normally")
    var signalled = false
    var output = Data()
    var result: Result<String, Error>?
    let execution = ProcessRunner.runInteractive(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "exec 0<&-; printf ready; sleep 0.2; printf done"], timeout: 3,
      onOutput: { data in
        output.append(data)
        if !signalled { signalled = true; ready.fulfill() }
      },
      completion: { result = $0; finished.fulfill() }
    )
    defer { execution.cancel() }
    await fulfillment(of: [ready], timeout: 2)
    do {
      try await send(Data("must not kill the app\n".utf8), to: execution)
      XCTFail("Expected closed pipe")
    } catch { XCTAssertEqual(error as? ProcessRunner.RunError, .inputClosed) }
    await fulfillment(of: [finished], timeout: 2)
    XCTAssertEqual(try XCTUnwrap(result).get(), "readydone")
    XCTAssertEqual(String(decoding: output, as: UTF8.self), "readydone")
  }

  @MainActor
  func testUnreadInputIsBoundedAndCancellationUnblocksPendingSend() async throws {
    let bounded = expectation(description: "Input backpressure reached")
    let sends = expectation(description: "Every input request settles")
    sends.expectedFulfillmentCount = 32
    let finished = expectation(description: "Cancelled process completed")
    var result: Result<String, Error>?
    var settled = 0
    var sawLimit = false
    let execution = ProcessRunner.runInteractive(
      executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"], timeout: 5,
      onOutput: { _ in XCTFail("sleep should not produce output") },
      completion: { result = $0; finished.fulfill() }
    )
    defer { execution.cancel() }
    // A kernel pipe may absorb the first 64 KiB even when never read. Flood
    // bounded requests without waiting for an unread request to drain.
    for _ in 0..<32 {
      execution.sendInput(Data(repeating: 65, count: 65_536)) { value in
        settled += 1
        if case .failure(let error) = value,
           error as? ProcessRunner.RunError == .inputLimitExceeded, !sawLimit {
          sawLimit = true
          bounded.fulfill()
        }
        sends.fulfill()
      }
    }
    await fulfillment(of: [bounded], timeout: 2)
    XCTAssertLessThan(settled, 32, "At least one accepted write must remain pending until cancellation")
    execution.cancel()
    await fulfillment(of: [sends, finished], timeout: 2)
    if case .failure(let error) = try XCTUnwrap(result) {
      XCTAssertTrue(error is CancellationError)
    } else { XCTFail("Expected cancellation") }
  }

  @MainActor
  func testInputExceedingLimitIsRejectedWithoutStoppingTheProcess() async throws {
    let finished = expectation(description: "Valid input still works")
    var result: Result<String, Error>?
    let execution = ProcessRunner.runInteractive(
      executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], timeout: 3,
      onOutput: { _ in }, completion: { result = $0; finished.fulfill() }
    )
    defer { execution.cancel() }
    do {
      try await send(Data(repeating: 65, count: 65_537), to: execution)
      XCTFail("Expected input limit")
    } catch { XCTAssertEqual(error as? ProcessRunner.RunError, .inputLimitExceeded) }
    try await send(Data("valid\n".utf8), to: execution)
    execution.closeInput()
    await fulfillment(of: [finished], timeout: 2)
    XCTAssertEqual(try XCTUnwrap(result).get(), "valid\n")
  }

  @MainActor
  func testPartialOutputIsDeliveredBeforeTimeoutAndNonzeroExit() async throws {
    for (script, timeout, code) in [("printf partial; sleep 1", 0.1, 0), ("printf failure >&2; exit 7", 3.0, 7)] {
      let finished = expectation(description: "Command failure")
      var received = Data()
      var result: Result<String, Error>?
      let execution = ProcessRunner.runInteractive(
        executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: timeout,
        onOutput: { received.append($0) }, completion: { result = $0; finished.fulfill() }
      )
      defer { execution.cancel() }
      await fulfillment(of: [finished], timeout: 2)
      XCTAssertEqual(String(decoding: received, as: UTF8.self), code == 0 ? "partial" : "failure")
      if case .failure(let error) = try XCTUnwrap(result) {
        if code == 0 { XCTAssertEqual(error as? ProcessRunner.RunError, .timedOut) }
        else { XCTAssertEqual((error as NSError).code, code) }
      } else { XCTFail("Expected failure") }
    }
  }

  @MainActor
  func testInteractiveOutputLimitAndMissingExecutableStillCompleteExactlyOnce() async {
    for executable in ["/usr/bin/yes", "/tmp/MaccyTests-\(UUID().uuidString)/missing"] {
      let finished = expectation(description: "Failure completes")
      finished.assertForOverFulfill = true
      var bytes = 0
      let execution = ProcessRunner.runInteractive(
        executable: URL(fileURLWithPath: executable), arguments: [], timeout: 1, maximumOutputBytes: 128,
        onOutput: { bytes += $0.count },
        completion: { value in
          if case .success = value { XCTFail("Expected failure") }
          finished.fulfill()
        }
      )
      defer { execution.cancel() }
      await fulfillment(of: [finished], timeout: 2)
      XCTAssertLessThanOrEqual(bytes, 128)
      XCTAssertEqual(bytes, executable == "/usr/bin/yes" ? 128 : 0)
    }
  }

  @MainActor
  func testConcurrentInteractiveInputAndOutputRemainIsolated() async throws {
    try await withThrowingTaskGroup(of: String.self) { group in
      for index in 0..<12 {
        group.addTask {
          try await withCheckedThrowingContinuation { continuation in
            let execution = ProcessRunner.runInteractive(
              executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], timeout: 3,
              onOutput: { _ in }, completion: { continuation.resume(with: $0) }
            )
            execution.sendInput(Data("fixture-\(index)".utf8)) { _ in }
            execution.closeInput()
          }
        }
      }
      var results = Set<String>()
      for try await result in group { results.insert(result) }
      XCTAssertEqual(results, Set((0..<12).map { "fixture-\($0)" }))
    }
  }

  @MainActor
  private func send(_ data: Data, to execution: ProcessRunner.Execution) async throws {
    try await withCheckedThrowingContinuation { continuation in
      execution.sendInput(data) { continuation.resume(with: $0) }
    }
  }
}
