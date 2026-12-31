import Foundation

// Only value snapshots cross this boundary. Registering a drag does no file IO;
// even coordinated access (which can hydrate cloud files) runs off the UI thread.
final class DragFilePreparation: @unchecked Sendable {
  typealias Prepare = @Sendable (URL, Progress) throws -> URL
  typealias Completion = @Sendable (Data?, Error?) -> Void
  typealias Status = @Sendable (UUID, URL, Progress, Bool, Error?) -> Void

  static let shared = DragFilePreparation()

  private let queue: OperationQueue
  private let prepare: Prepare?
  private let status: Status

  init(queue: OperationQueue = OperationQueue(), prepare: Prepare? = nil,
       status: @escaping Status = { id, url, progress, finished, error in
         DispatchQueue.main.async {
           if finished {
             DragProgressPanel.shared.finish(id: id, error: error)
           } else {
             DragProgressPanel.shared.begin(id: id, filename: url.lastPathComponent, progress: progress)
           }
         }
       }) {
    self.queue = queue
    self.prepare = prepare
    self.status = status
    queue.name = "xyz.raszkiewicz.MaccyExtended.DragFilePreparation"
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = 2
  }

  @discardableResult
  func load(url: URL, completion: @escaping Completion) -> Progress {
    let operation = DragFileOperation(url: url, prepare: prepare, status: status, completion: completion)
    status(operation.id, url, operation.progress, false, nil)
    queue.addOperation(operation)
    return operation.progress
  }
}

private final class DragFileOperation: Operation, @unchecked Sendable {
  let id = UUID()
  let progress = Progress(totalUnitCount: -1)
  private let lock = NSLock()
  private let url: URL
  private let prepare: DragFilePreparation.Prepare?
  private let status: DragFilePreparation.Status
  private var completion: DragFilePreparation.Completion?
  private var coordinator: NSFileCoordinator?

  init(url: URL, prepare: DragFilePreparation.Prepare?, status: @escaping DragFilePreparation.Status,
       completion: @escaping DragFilePreparation.Completion) {
    self.url = url
    self.prepare = prepare
    self.status = status
    self.completion = completion
    super.init()
    progress.kind = .file
    progress.setUserInfoObject(url, forKey: .fileURLKey)
    progress.cancellationHandler = { [weak self] in self?.cancel() }
  }

  override func main() {
    guard !isCancelled else { finish(nil, error: CancellationError()); return }
    do {
      let preparedURL = try prepare?(url, progress) ?? coordinateRead()
      guard !isCancelled else { throw CancellationError() }
      // URL.dataRepresentation can contain an unescaped filesystem path.
      // Pasteboard readers parse a URL string, so escape literal #, % and ?.
      finish(Data(preparedURL.absoluteString.utf8), error: nil)
    } catch {
      finish(nil, error: error)
    }
  }

  private func coordinateRead() throws -> URL {
    let coordinator = NSFileCoordinator(filePresenter: nil)
    lock.withLock { self.coordinator = coordinator }
    defer { lock.withLock { self.coordinator = nil } }
    guard !isCancelled else { throw CancellationError() }
    var error: NSError?
    var preparedURL: URL?
    // Unlike metadata-only access, this waits for cloud contents to become
    // available. No data is loaded into RAM or copied to a staging directory.
    coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { readableURL in
      preparedURL = readableURL
    }
    if let error { throw error }
    guard let preparedURL else { throw CocoaError(.fileReadUnknown) }
    return preparedURL
  }

  override func cancel() {
    super.cancel()
    // Foundation explicitly allows cancelling a coordinator from any thread.
    let coordinator = lock.withLock { self.coordinator }
    coordinator?.cancel()
    finish(nil, error: CancellationError())
  }

  private func finish(_ data: Data?, error: Error?) {
    let completion = lock.withLock {
      let completion = self.completion
      self.completion = nil
      return completion
    }
    guard let completion else { return }
    if error == nil {
      progress.totalUnitCount = 1
      progress.completedUnitCount = 1
    }
    status(id, url, progress, true, error)
    completion(data, error)
  }
}
