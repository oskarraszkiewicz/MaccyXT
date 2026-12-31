import Darwin
import Foundation

/// All state belongs to the execution queue. Writes are nonblocking and bounded,
/// so a child that never reads stdin cannot block output, cancellation or the UI.
final class ProcessStandardInput {
  let pipe = Pipe()
  private let queue: DispatchQueue
  private let maximumPendingBytes = 65_536
  private var writer: DispatchSourceWrite?
  private var writerResumed = false
  private var closed = false
  private var eofRequested = false
  private var pendingBytes = 0
  private var requests: [Request] = []

  private struct Request {
    let data: Data
    var position = 0
    let completion: (Result<Void, Error>) -> Void
  }

  init(queue: DispatchQueue) { self.queue = queue }

  func prepare() throws {
    let descriptor = pipe.fileHandleForWriting.fileDescriptor
    let flags = fcntl(descriptor, F_GETFL)
    guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0,
          fcntl(descriptor, F_SETNOSIGPIPE, 1) >= 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    let writer = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
    writer.setEventHandler { [weak self] in self?.flush() }
    writer.setCancelHandler { [handle = pipe.fileHandleForWriting] in try? handle.close() }
    self.writer = writer
  }

  func didLaunch() { try? pipe.fileHandleForReading.close() }

  func send(_ data: Data, completion: @escaping (Result<Void, Error>) -> Void) {
    guard !closed, !eofRequested else {
      completion(.failure(ProcessRunner.RunError.inputClosed))
      return
    }
    guard data.count <= maximumPendingBytes - pendingBytes, requests.count < 128 else {
      completion(.failure(ProcessRunner.RunError.inputLimitExceeded))
      return
    }
    guard !data.isEmpty else { completion(.success(())); return }
    requests.append(Request(data: data, completion: completion))
    pendingBytes += data.count
    resumeWriter()
    flush()
  }

  func closeAfterDraining() {
    guard !closed else { return }
    eofRequested = true
    if requests.isEmpty { close() }
  }

  func abort(with error: Error) {
    guard !closed else { return }
    let pending = requests
    requests.removeAll()
    pendingBytes = 0
    close()
    pending.forEach { $0.completion(.failure(error)) }
  }

  private func flush() {
    guard !closed else { return }
    let descriptor = pipe.fileHandleForWriting.fileDescriptor
    var budget = 65_536
    while !requests.isEmpty, budget > 0 {
      let position = requests[0].position
      let amount = min(requests[0].data.count - position, budget)
      let written = requests[0].data.withUnsafeBytes { buffer in
        Darwin.write(descriptor, buffer.baseAddress!.advanced(by: position), amount)
      }
      if written > 0 {
        requests[0].position += written
        pendingBytes -= written
        budget -= written
        if requests[0].position == requests[0].data.count {
          let completed = requests.removeFirst()
          completed.completion(.success(()))
        }
      } else if written < 0, errno == EINTR {
        continue
      } else if written < 0, errno == EAGAIN || errno == EWOULDBLOCK {
        return
      } else {
        let error: Error = written < 0 && errno == EPIPE
          ? ProcessRunner.RunError.inputClosed : NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        abort(with: error)
        return
      }
    }
    if requests.isEmpty {
      if eofRequested { close() } else { suspendWriter() }
    }
  }

  private func resumeWriter() {
    guard let writer, !writerResumed else { return }
    writer.resume()
    writerResumed = true
  }

  private func suspendWriter() {
    guard let writer, writerResumed else { return }
    writer.suspend()
    writerResumed = false
  }

  private func close() {
    closed = true
    try? pipe.fileHandleForReading.close()
    if let writer {
      // Suspended sources must be balanced before cancellation/destruction.
      resumeWriter()
      writer.cancel()
      self.writer = nil
    } else {
      try? pipe.fileHandleForWriting.close()
    }
  }
}
