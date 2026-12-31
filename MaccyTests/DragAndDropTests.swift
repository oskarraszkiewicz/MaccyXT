import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import Maccy

@MainActor
final class DragAndDropTests: XCTestCase {
  func testProviderIsLazyAndSlowPreparationDoesNotBlockMainThread() async throws {
    let started = expectation(description: "worker started")
    let completed = expectation(description: "URL delivered")
    let heartbeat = expectation(description: "main thread remains responsive")
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let preparation = DragFilePreparation(prepare: { url, _ in
      XCTAssertFalse(Thread.isMainThread)
      started.fulfill()
      guard gate.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileReadUnknown) }
      return url
    }, status: { _, _, _, _, _ in })
    let url = URL(fileURLWithPath: "/synthetic/slow cloud file.txt", isDirectory: false)
    let provider = MaccyDragSource.urlProvider(for: url, preparation: preparation)
    XCTAssertEqual(provider.registeredTypeIdentifiers, [UTType.fileURL.identifier])
    XCTAssertEqual(provider.suggestedName, "slow cloud file.txt")
    let progress = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, error in
      XCTAssertNil(error)
      XCTAssertEqual(data, Data(url.absoluteString.utf8))
      completed.fulfill()
    }
    await fulfillment(of: [started], timeout: 3)
    XCTAssertFalse(progress.isFinished)
    DispatchQueue.main.async { heartbeat.fulfill() }
    await fulfillment(of: [heartbeat], timeout: 1)
    gate.signal()
    await fulfillment(of: [completed], timeout: 3)
  }

  func testUnrequestedProviderDoesNotStartPreparation() async {
    let queue = OperationQueue()
    queue.isSuspended = true
    defer { queue.isSuspended = false }
    let preparation = DragFilePreparation(queue: queue, prepare: { url, _ in
      XCTFail("An unrequested drag must not read or download a file")
      return url
    }, status: { _, _, _, _, _ in XCTFail("No progress before a receiver requests the file") })
    let url = URL(fileURLWithPath: "/synthetic/not downloaded.txt", isDirectory: false)
    let provider = MaccyDragSource.urlProvider(for: url, preparation: preparation)
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
    XCTAssertEqual(queue.operationCount, 0)
  }

  func testCancellationCompletesImmediatelyAndDiscardsLateWorkerResult() async {
    let started = expectation(description: "worker started")
    let cancelled = expectation(description: "cancelled completion")
    cancelled.assertForOverFulfill = true
    let workerFinished = expectation(description: "worker finished")
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let preparation = DragFilePreparation(prepare: { url, _ in
      started.fulfill()
      _ = gate.wait(timeout: .now() + 5)
      defer { workerFinished.fulfill() }
      return url
    }, status: { _, _, _, _, _ in })
    let progress = preparation.load(url: URL(fileURLWithPath: "/synthetic/slow", isDirectory: false)) { data, error in
      XCTAssertNil(data)
      XCTAssertTrue(error is CancellationError)
      cancelled.fulfill()
    }
    await fulfillment(of: [started], timeout: 3)
    progress.cancel()
    await fulfillment(of: [cancelled], timeout: 1)
    gate.signal()
    await fulfillment(of: [workerFinished], timeout: 3)
  }

  func testQueuedCancellationNeverRunsPreparation() async {
    let queue = OperationQueue()
    queue.isSuspended = true
    defer { queue.isSuspended = false }
    let completed = expectation(description: "queued cancellation")
    let preparation = DragFilePreparation(queue: queue, prepare: { url, _ in
      XCTFail("Cancelled queued work must not download anything")
      return url
    }, status: { _, _, _, _, _ in })
    let progress = preparation.load(url: URL(fileURLWithPath: "/synthetic/queued", isDirectory: false)) { data, error in
      XCTAssertNil(data)
      XCTAssertTrue(error is CancellationError)
      completed.fulfill()
    }
    progress.cancel()
    await fulfillment(of: [completed], timeout: 1)
  }

  func testPreparationErrorsAreDeliveredWithoutAURL() async {
    let completed = expectation(description: "preparation failed")
    let preparation = DragFilePreparation(prepare: { _, _ in
      throw CocoaError(.fileReadNoPermission)
    }, status: { _, _, _, _, _ in })
    preparation.load(url: URL(fileURLWithPath: "/synthetic/denied", isDirectory: false)) { data, error in
      XCTAssertNil(data)
      XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoPermission)
      completed.fulfill()
    }
    await fulfillment(of: [completed], timeout: 3)
  }

  func testRealLocalFileAndFolderCoordinationPreservesOriginalURLs() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("żółty plik #1.txt", isDirectory: false)
    try Data("synthetic drag fixture".utf8).write(to: url)
    let preparation = DragFilePreparation(status: { _, _, _, _, _ in })
    for original in [url, root] {
      let completed = expectation(description: "coordinated URL")
      preparation.load(url: original) { data, error in
        XCTAssertNil(error)
        XCTAssertEqual(data, Data(original.absoluteString.utf8))
        completed.fulfill()
      }
      await fulfillment(of: [completed], timeout: 3)
    }
  }

  func testWebsiteDragDoesNotUseFilePreparation() async throws {
    let result = QuickSearchResult(category: .website, title: "Example", subtitle: "", icon: nil,
                                   action: .open(URL(string: "https://example.com/path?q=test")!))
    let provider = MaccyDragSource.provider(for: result)
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.url.identifier))
    XCTAssertFalse(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
    let completed = expectation(description: "website URL")
    provider.loadDataRepresentation(forTypeIdentifier: UTType.url.identifier) { data, error in
      XCTAssertNil(error)
      XCTAssertEqual(data, result.url.map { Data($0.absoluteString.utf8) })
      completed.fulfill()
    }
    await fulfillment(of: [completed], timeout: 3)
  }

  func testURLObjectConsumersCanReadDeferredFileRepresentation() async {
    let preparation = DragFilePreparation(prepare: { url, _ in url }, status: { _, _, _, _, _ in })
    let url = URL(fileURLWithPath: "/synthetic/żółty plik #1 50%?.txt", isDirectory: false)
    let provider = MaccyDragSource.urlProvider(for: url, preparation: preparation)
    XCTAssertTrue(provider.canLoadObject(ofClass: NSURL.self))
    let completed = expectation(description: "URL object consumer")
    provider.loadObject(ofClass: NSURL.self) { object, error in
      XCTAssertNil(error)
      XCTAssertEqual(object as? URL, url)
      completed.fulfill()
    }
    await fulfillment(of: [completed], timeout: 3)
  }

  func testProgressSurvivesMultipleOperationsAndClearsWithoutShowingWindows() {
    let panel = DragProgressPanel.shared
    let first = UUID()
    let second = UUID()
    let progress = Progress(totalUnitCount: -1)
    panel.begin(id: first, filename: "first.txt", progress: progress)
    panel.begin(id: second, filename: "second.txt", progress: Progress(totalUnitCount: -1))
    XCTAssertEqual(panel.activeCount, 2)
    XCTAssertNotNil(panel.displayedFilename)
    XCTAssertFalse(panel.isPanelVisible)
    progress.cancel()
    panel.finish(id: first, error: CancellationError())
    XCTAssertEqual(panel.activeCount, 1)
    XCTAssertEqual(panel.displayedFilename, "second.txt")
    panel.finish(id: second, error: nil)
    panel.finish(id: second, error: nil)
    XCTAssertEqual(panel.activeCount, 0)
    XCTAssertNil(panel.displayedFilename)
    XCTAssertFalse(panel.isPanelVisible)
  }
}
