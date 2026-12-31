import Darwin
import Foundation

enum ProcessRunner {
  private static let detachedQueue = DispatchQueue(label: "Maccy.ProcessRunner.detached", qos: .userInitiated)

  enum RunError: LocalizedError, Equatable {
    case timedOut
    case outputLimitExceeded
    case inputClosed
    case inputLimitExceeded
    case invalidUTF8

    var errorDescription: String? {
      switch self {
      case .timedOut: return String(localized: "Command timed out.")
      case .outputLimitExceeded: return String(localized: "Command produced too much output.")
      case .inputClosed: return String(localized: "Command input is closed.")
      case .inputLimitExceeded: return String(localized: "Too much input is waiting to be sent.")
      case .invalidUTF8: return String(localized: "Command output is not valid UTF-8 text.")
      }
    }
  }

  /// Bounds both the lifetime and the combined stdout/stderr of a command.
  @discardableResult
  static func run(
    executable: URL,
    arguments: [String],
    timeout: TimeInterval = 30,
    maximumOutputBytes: Int = 1_048_576,
    completion: ((Result<String, Error>) -> Void)? = nil
  ) -> Execution {
    let execution = Execution(executable: executable, arguments: arguments,
                              timeout: timeout, maximumOutputBytes: maximumOutputBytes)
    execution.start { result in
      DispatchQueue.main.async { completion?(result) }
    }
    return execution
  }

  /// A line-oriented console, not a pseudo-terminal. Callbacks arrive on the
  /// main queue, with every accepted output byte delivered before completion.
  @discardableResult
  static func runInteractive(
    executable: URL,
    arguments: [String],
    timeout: TimeInterval? = 30,
    maximumOutputBytes: Int = 1_048_576,
    onOutput: @escaping (Data) -> Void,
    completion: @escaping (Result<String, Error>) -> Void
  ) -> Execution {
    let execution = Execution(
      executable: executable, arguments: arguments, timeout: timeout,
      maximumOutputBytes: maximumOutputBytes, acceptsInput: true,
      onOutput: { data in DispatchQueue.main.async { onOutput(data) } }
    )
    execution.start { result in DispatchQueue.main.async { completion(result) } }
    return execution
  }

  static func output(
    executable: URL,
    arguments: [String],
    timeout: TimeInterval = 30,
    maximumOutputBytes: Int = 1_048_576
  ) async throws -> String {
    let execution = Execution(executable: executable, arguments: arguments,
                              timeout: timeout, maximumOutputBytes: maximumOutputBytes)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        execution.start { continuation.resume(with: $0) }
      }
    } onCancel: {
      execution.cancel()
    }
  }

  /// Feeds exact UTF-8 bytes, then EOF. Only stdout becomes the result; stderr
  /// remains diagnostic, and both streams count toward the output limit.
  static func transform(
    executable: URL, arguments: [String], input: Data,
    timeout: TimeInterval = 30, maximumOutputBytes: Int = 1_048_576
  ) async throws -> String {
    let execution = Execution(
      executable: executable, arguments: arguments, timeout: timeout,
      maximumOutputBytes: maximumOutputBytes, acceptsInput: true,
      initialInput: input, separatesStandardError: true
    )
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        execution.start { continuation.resume(with: $0) }
      }
    } onCancel: { execution.cancel() }
  }

  /// Starts a process without waiting for it or connecting it to Maccy's standard streams.
  ///
  /// This is intended for commands that hand work off to another application and may
  /// remain blocked by that application or a system permission prompt.
  static func launchDetached(
    executable: URL,
    arguments: [String],
    completion: ((Result<Void, Error>) -> Void)? = nil
  ) {
    detachedQueue.async {
      let execution = DetachedExecution(executable: executable, arguments: arguments)
      execution.start { result in
        DispatchQueue.main.async { completion?(result) }
      }
    }
  }

  private final class DetachedExecution: @unchecked Sendable {
    private let process = Process()
    private var retainUntilTermination: DetachedExecution?

    init(executable: URL, arguments: [String]) {
      process.executableURL = executable
      process.arguments = arguments
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
    }

    func start(completion: @escaping (Result<Void, Error>) -> Void) {
      retainUntilTermination = self
      process.terminationHandler = { [weak self] _ in
        self?.retainUntilTermination = nil
      }
      do {
        try process.run()
        completion(.success(()))
      } catch {
        retainUntilTermination = nil
        completion(.failure(error))
      }
    }
  }

  final class Execution: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Maccy.ProcessRunner.\(UUID().uuidString)")
    private let process = Process()
    private let pipe = Pipe()
    private let errorPipe: Pipe?
    private let timeout: TimeInterval?
    private let maximumOutputBytes: Int
    private let onOutput: ((Data) -> Void)?
    private var input: ProcessStandardInput?
    private var reader: DispatchSourceRead?
    private var errorReader: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var completion: ((Result<String, Error>) -> Void)?
    private var output = Data()
    private var errorOutput = Data()
    private var initialInput: Data?
    private var exitStatus: Int32?
    private var reachedEOF = false
    private var reachedErrorEOF = true
    private var cancelled = false
    private var finished = false

    fileprivate init(
      executable: URL, arguments: [String], timeout: TimeInterval?, maximumOutputBytes: Int,
      acceptsInput: Bool = false, onOutput: ((Data) -> Void)? = nil,
      initialInput: Data? = nil, separatesStandardError: Bool = false
    ) {
      process.executableURL = executable
      process.arguments = arguments
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = pipe
      errorPipe = separatesStandardError ? Pipe() : nil
      process.standardError = errorPipe ?? pipe
      self.initialInput = initialInput
      reachedErrorEOF = !separatesStandardError
      self.timeout = timeout.map { $0.isFinite && $0 > 0 ? $0 : 30 }
      self.maximumOutputBytes = max(1, maximumOutputBytes)
      self.onOutput = onOutput
      if acceptsInput {
        let input = ProcessStandardInput(queue: queue)
        self.input = input
        process.standardInput = input.pipe
      }
    }

    fileprivate func start(completion: @escaping (Result<String, Error>) -> Void) {
      queue.async { [self] in
        self.completion = completion
        guard !self.cancelled else {
          self.finish(.failure(CancellationError()))
          return
        }
        let descriptor = self.pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
          self.finish(.failure(NSError(domain: NSPOSIXErrorDomain, code: Int(errno))))
          return
        }
        self.process.terminationHandler = { [weak self] process in
          guard let self else { return }
          self.queue.async {
            self.exitStatus = process.terminationStatus
            self.finishIfExited()
          }
        }
        do {
          try self.input?.prepare()
          if let errorPipe = self.errorPipe {
            let descriptor = errorPipe.fileHandleForReading.fileDescriptor
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
              throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
          }
          try self.process.run()
        } catch {
          self.finish(.failure(error))
          return
        }
        try? self.pipe.fileHandleForWriting.close()
        self.input?.didLaunch()

        let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: self.queue)
        reader.setEventHandler { self.readOutput(descriptor: descriptor) }
        reader.setCancelHandler { [pipe = self.pipe] in try? pipe.fileHandleForReading.close() }
        self.reader = reader
        reader.resume()

        if let errorPipe = self.errorPipe {
          try? errorPipe.fileHandleForWriting.close()
          let descriptor = errorPipe.fileHandleForReading.fileDescriptor
          let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: self.queue)
          reader.setEventHandler { self.readOutput(descriptor: descriptor, isError: true) }
          reader.setCancelHandler { try? errorPipe.fileHandleForReading.close() }
          self.errorReader = reader
          reader.resume()
        }
        if self.initialInput != nil { self.sendInitialInput(at: 0) }

        if let timeout = self.timeout {
          let timer = DispatchSource.makeTimerSource(queue: self.queue)
          timer.schedule(deadline: .now() + timeout)
          timer.setEventHandler { self.finish(.failure(RunError.timedOut)) }
          self.timer = timer
          timer.resume()
        }
      }
    }

    private func sendInitialInput(at offset: Int) {
      guard !finished, let data = initialInput, let input else { return }
      guard offset < data.count else {
        initialInput = nil
        input.closeAfterDraining()
        return
      }
      let end = min(offset + 16_384, data.count)
      input.send(data.subdata(in: offset..<end)) { result in
        switch result {
        case .success:
          self.queue.async { self.sendInitialInput(at: end) }
        case .failure(let error):
          if error as? RunError == .inputClosed {
            // Filters such as head may deliberately stop reading early. Their
            // exit status and output still decide whether the transform succeeded.
            self.initialInput = nil
          } else { self.finish(.failure(error)) }
        }
      }
    }

    /// Enqueues bounded input without blocking the main thread or output reader.
    func sendInput(_ data: Data, completion: @escaping (Result<Void, Error>) -> Void) {
      queue.async {
        let callback: (Result<Void, Error>) -> Void = { result in
          DispatchQueue.main.async { completion(result) }
        }
        guard !self.finished, let input = self.input else {
          callback(.failure(RunError.inputClosed))
          return
        }
        input.send(data, completion: callback)
      }
    }

    /// Sends EOF after previously accepted bytes have drained.
    func closeInput() { queue.async { self.input?.closeAfterDraining() } }

    func cancel() {
      queue.async {
        self.cancelled = true
        // Cancellation may arrive before start installs the continuation.
        if self.completion != nil { self.finish(.failure(CancellationError())) }
      }
    }

    private func readOutput(descriptor: Int32, isError: Bool = false) {
      guard !finished else { return }
      var buffer = [UInt8](repeating: 0, count: 16_384)
      var batch = Data()
      func emit() {
        if !batch.isEmpty { onOutput?(batch); batch.removeAll(keepingCapacity: true) }
      }
      while true {
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count > 0 {
          guard count <= maximumOutputBytes - output.count - errorOutput.count else {
            let remaining = maximumOutputBytes - output.count - errorOutput.count
            if isError { errorOutput.append(contentsOf: buffer.prefix(remaining)) }
            else { output.append(contentsOf: buffer.prefix(remaining)) }
            if onOutput != nil { batch.append(contentsOf: buffer.prefix(remaining)) }
            emit()
            finish(.failure(RunError.outputLimitExceeded))
            return
          }
          if isError { errorOutput.append(contentsOf: buffer.prefix(count)) }
          else { output.append(contentsOf: buffer.prefix(count)) }
          if onOutput != nil { batch.append(contentsOf: buffer.prefix(count)) }
          // Bound each event and yield to stdin/cancellation between batches.
          if batch.count >= 65_536 { emit(); return }
        } else if count == 0 {
          emit()
          if isError {
            reachedErrorEOF = true
            errorReader?.cancel()
            errorReader = nil
          } else {
            reachedEOF = true
            reader?.cancel()
            reader = nil
          }
          finishIfExited()
          return
        } else if errno == EINTR {
          continue
        } else if errno == EAGAIN || errno == EWOULDBLOCK {
          emit()
          return
        } else {
          emit()
          finish(.failure(NSError(domain: NSPOSIXErrorDomain, code: Int(errno))))
          return
        }
      }
    }

    private func finishIfExited() {
      guard !finished, reachedEOF, reachedErrorEOF, let exitStatus else { return }
      let value = String(decoding: output, as: UTF8.self)
      if exitStatus == 0 {
        if errorPipe != nil, String(data: output, encoding: .utf8) == nil {
          finish(.failure(RunError.invalidUTF8))
        } else { finish(.success(value)) }
      } else {
        let diagnostic = errorPipe == nil ? value : String(decoding: errorOutput, as: UTF8.self)
        finish(.failure(NSError(
          domain: "Maccy.ScriptCommand",
          code: Int(exitStatus),
          userInfo: [NSLocalizedDescriptionKey: diagnostic.isEmpty
            ? String(localized: "Command failed.") : diagnostic.displaySafeShortened(to: 2_000)]
        )))
      }
    }

    private func finish(_ result: Result<String, Error>) {
      guard !finished else { return }
      finished = true
      timer?.setEventHandler {}
      timer?.cancel()
      timer = nil
      let hadReader = reader != nil || reachedEOF
      let hadErrorReader = errorReader != nil || reachedErrorEOF
      reader?.setEventHandler {}
      reader?.cancel()
      reader = nil
      errorReader?.setEventHandler {}
      errorReader?.cancel()
      errorReader = nil
      process.terminationHandler = nil
      input?.abort(with: RunError.inputClosed)
      input = nil
      try? pipe.fileHandleForWriting.close()
      try? errorPipe?.fileHandleForWriting.close()
      if !hadReader { try? pipe.fileHandleForReading.close() }
      if !hadErrorReader { try? errorPipe?.fileHandleForReading.close() }
      if process.isRunning {
        process.terminate()
        // A user command may ignore SIGTERM. Only signal our own still-running
        // child, never a cached PID belonging to another process.
        queue.asyncAfter(deadline: .now() + 1) { [process] in
          if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
      }
      let callback = completion
      completion = nil
      output.removeAll()
      errorOutput.removeAll()
      initialInput = nil
      callback?(result)
    }
  }
}
