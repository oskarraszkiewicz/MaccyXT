import Foundation
import Observation

/// A transient console. Logs/input are never persisted or copied automatically.
@MainActor
@Observable
final class ScriptConsoleSession {
  enum State: Equatable {
    case ready
    case running
    case completed
    case failed(String)
    case stopped
  }

  let command: ScriptCommand
  private(set) var state = State.ready
  private(set) var log = ""
  private(set) var inputOpen = false
  private(set) var isSending = false
  private(set) var inputError: String?
  var inputText = ""

  @ObservationIgnored private let timeout: TimeInterval?
  @ObservationIgnored private var execution: ProcessRunner.Execution?
  @ObservationIgnored private var decoder = ConsoleUTF8Decoder()
  @ObservationIgnored private var onCompletion: ((Result<String, Error>) -> Void)?

  init(
    command: ScriptCommand, timeout: TimeInterval?,
    onCompletion: @escaping (Result<String, Error>) -> Void = { _ in }
  ) {
    self.command = command
    self.timeout = timeout
    self.onCompletion = onCompletion
  }

  var canSend: Bool { state == .running && inputOpen && !isSending }

  deinit { execution?.cancel() }

  func start() {
    guard state == .ready else { return }
    state = .running
    inputOpen = true
    execution = ProcessRunner.runInteractive(
      executable: URL(fileURLWithPath: command.executable), arguments: command.arguments, timeout: timeout,
      onOutput: { [weak self] data in
        guard let self else { return }
        self.log += self.decoder.append(data)
      },
      completion: { [weak self] result in self?.finish(result) }
    )
  }

  /// An empty line is valid input. Content is sent literally, with one newline.
  func sendLine() {
    guard canSend, let execution else { return }
    let text = inputText
    guard text.utf8.count < 65_536 else {
      inputError = ProcessRunner.RunError.inputLimitExceeded.localizedDescription
      return
    }
    isSending = true
    inputError = nil
    execution.sendInput(Data((text + "\n").utf8)) { [weak self] result in
      guard let self, self.state == .running else { return }
      self.isSending = false
      switch result {
      case .success:
        if self.inputText == text { self.inputText = "" }
      case .failure(let error):
        self.inputError = error.localizedDescription
        if error as? ProcessRunner.RunError == .inputClosed { self.inputOpen = false }
      }
    }
  }

  func sendEOF() {
    guard state == .running, inputOpen else { return }
    inputOpen = false
    execution?.closeInput()
  }

  func stop() {
    guard state == .running else { return }
    state = .stopped
    inputOpen = false
    isSending = false
    execution?.cancel()
    notifyCompletion(.failure(CancellationError()))
  }

  private func finish(_ result: Result<String, Error>) {
    log += decoder.finish()
    execution = nil
    inputOpen = false
    isSending = false
    if state != .stopped {
      switch result {
      case .success: state = .completed
      case .failure(let error):
        state = error is CancellationError ? .stopped : .failed(error.localizedDescription)
      }
    }
    notifyCompletion(result)
  }

  private func notifyCompletion(_ result: Result<String, Error>) {
    let callback = onCompletion
    onCompletion = nil
    callback?(result)
  }
}

/// Retain only an incomplete trailing scalar between pipe reads. Repair invalid
/// UTF-8 like ProcessRunner's final String decoder, without corrupting split emoji.
struct ConsoleUTF8Decoder {
  private var pending = Data()

  mutating func append(_ data: Data) -> String {
    var bytes = Array(pending)
    bytes.append(contentsOf: data)
    pending.removeAll(keepingCapacity: true)
    guard !bytes.isEmpty else { return "" }
    var lead = bytes.count - 1
    while lead > 0, bytes.count - lead < 4, bytes[lead] & 0xC0 == 0x80 { lead -= 1 }
    let expected: Int
    switch bytes[lead] {
    case 0xC2...0xDF: expected = 2
    case 0xE0...0xEF: expected = 3
    case 0xF0...0xF4: expected = 4
    default: expected = 1
    }
    if bytes.count - lead < expected {
      pending.append(contentsOf: bytes[lead...])
      bytes.removeSubrange(lead...)
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  mutating func finish() -> String {
    defer { pending.removeAll() }
    return String(decoding: pending, as: UTF8.self)
  }
}
