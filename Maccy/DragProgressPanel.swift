import AppKit
import SwiftUI

/// A small, non-activating panel for files that take long enough to prepare.
@MainActor
final class DragProgressPanel {
  static let shared = DragProgressPanel()

  private struct Operation {
    let filename: String
    let progress: Progress
  }

  private var operations: [UUID: Operation] = [:]
  private var panel: NSPanel?
  private var showTask: Task<Void, Never>?
  private var generation = 0

  // Kept internal for lifecycle tests, without needing to show a window.
  var activeCount: Int { operations.count }
  var isPanelVisible: Bool { panel?.isVisible ?? false }
  var displayedFilename: String? { operations.values.first?.filename }

  private init() {}

  func begin(id: UUID, filename: String, progress: Progress) {
    operations[id] = Operation(filename: filename, progress: progress)
    guard !AppDelegate.isTesting else { return }
    scheduleShowIfNeeded()
  }

  func finish(id: UUID, error: Error?) {
    guard let operation = operations.removeValue(forKey: id) else { return }
    if let error, !operation.progress.isCancelled, !AppDelegate.isTesting {
      AppState.shared.appDelegate?.showToast(error.localizedDescription)
    }
    if operations.isEmpty {
      generation += 1
      showTask?.cancel()
      showTask = nil
      detachAndClosePanel()
    } else if isPanelVisible {
      updatePanelContent()
    }
  }

  private func scheduleShowIfNeeded() {
    guard showTask == nil, !isPanelVisible else {
      if isPanelVisible { updatePanelContent() }
      return
    }
    generation += 1
    let scheduledGeneration = generation
    showTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(300))
      guard let self, !Task.isCancelled, self.generation == scheduledGeneration else { return }
      self.showTask = nil
      guard !self.operations.isEmpty, !AppDelegate.isTesting else { return }
      self.showPanel()
    }
  }

  private func showPanel() {
    let panel = self.panel ?? makePanel()
    self.panel = panel
    updatePanelContent()
    panel.orderFrontRegardless()
  }

  private func updatePanelContent() {
    guard let panel else { return }
    let first = operations.first
    panel.contentView = NSHostingView(rootView: DragProgressView(
      filename: first?.value.filename ?? "",
      count: operations.count,
      cancel: { [weak self] in
        first?.value.progress.cancel()
        if let first { self?.finish(id: first.key, error: nil) }
      }
    ))
    panel.contentView?.layoutSubtreeIfNeeded()
    panel.setContentSize(panel.contentView?.fittingSize ?? NSSize(width: 280, height: 90))
  }

  private func detachAndClosePanel() {
    guard let panel else { return }
    panel.orderOut(nil)
    panel.contentView = nil
    self.panel = nil
  }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 96),
      styleMask: [.titled, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.title = NSLocalizedString("drag_progress_title", comment: "")
    panel.isReleasedWhenClosed = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.center()
    return panel
  }
}

private struct DragProgressView: View {
  let filename: String
  let count: Int
  let cancel: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      ProgressView().controlSize(.regular)
      VStack(alignment: .leading, spacing: 4) {
        Text("Preparing file…")
          .font(.headline)
        Text(count > 1
          ? String(format: NSLocalizedString("drag_progress_multiple_files", comment: ""), count)
          : filename)
          .font(.subheadline)
          .lineLimit(1)
          .truncationMode(.middle)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      Button("Cancel", action: cancel)
        .keyboardShortcut(.cancelAction)
    }
    .padding(16)
    .frame(width: 360)
  }
}
