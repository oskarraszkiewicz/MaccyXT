import Foundation

/// Keep a fast reopen path, but not a permanent cache for a hidden panel.
@MainActor
final class PopupMemoryController {
  private let idleDelay: Duration
  private let clearSearchCache: @MainActor () async -> Void
  private var observer: MemoryPressureObserver?
  private var isOpen = false
  private var underPressure = false
  private(set) var idleTask: Task<Void, Never>?

  init(idleDelay: Duration = .seconds(8), clearSearchCache: @escaping @MainActor () async -> Void) {
    self.idleDelay = idleDelay
    self.clearSearchCache = clearSearchCache
  }

  deinit { idleTask?.cancel() }

  func startObserving() {
    observer = MemoryPressureObserver { [weak self] event in
      Task { @MainActor [weak self] in self?.handleMemoryPressure(event) }
    }
  }

  func opened() {
    isOpen = true
    idleTask?.cancel()
    idleTask = nil
  }

  func closed() {
    isOpen = false
    scheduleCleanup(after: underPressure ? .zero : idleDelay)
  }

  func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
    underPressure = !event.intersection([.warning, .critical]).isEmpty
    ImageThumbnailLoader.shared.handleMemoryPressure(event)
    FileThumbnailLoader.shared.handleMemoryPressure(event)
    HistoryRTFTextCache.shared.setCachingEnabled(!underPressure)
    if underPressure { ApplicationImage.clearCache() }
    if underPressure && !isOpen { scheduleCleanup(after: .zero) }
  }

  private func scheduleCleanup(after delay: Duration) {
    idleTask?.cancel()
    idleTask = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard let self, !Task.isCancelled, !self.isOpen else { return }
      // Drop late thumbnails that completed after the panel closed.
      ImageThumbnailLoader.shared.removeAllCachedImages()
      FileThumbnailLoader.shared.removeAllCachedImages()
      ApplicationImage.clearCache()
      UnicodeCatalog.releaseIdleCatalog()
      HistoryRTFTextCache.shared.clearCache()
      await self.clearSearchCache()
    }
  }
}
