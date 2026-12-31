import Darwin
import Foundation

/// Watches `Integrations/outbox` for submissions addressed to MaccyXT's own
/// applet. The outbox is shared by local integrations, so every file is
/// validated and only MaccyXT's own submissions are consumed.
@MainActor
final class AppletOutboxObserver {
  static let shared = AppletOutboxObserver(applicationSupport: AppletWire.applicationSupport) {
    AppletActionHandler.shared.perform($0)
  }

  struct Submission: Equatable, Decodable {
    let version: Int
    let id: String
    let sourceID: String
    let actionID: String
    let submittedAt: Date
  }

  private let applicationSupport: URL
  private let perform: (String) -> Void
  private var task: Task<Void, Never>?
  private var processed: [String: Date] = [:]

  init(applicationSupport: URL, perform: @escaping (String) -> Void) {
    self.applicationSupport = applicationSupport
    self.perform = perform
  }

  func start() {
    guard MenuBarStudio.isEnabled, task == nil else { return }
    // The Studio encoder writes ISO-8601 dates at whole-second precision.
    let since = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    task = Task { [weak self] in
      while !Task.isCancelled && MenuBarStudio.isEnabled {
        self?.scan(since: since)
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
      }
    }
  }

  func stop() {
    task?.cancel()
    task = nil
  }

  /// Reads and handles every pending submission once.
  func scan(since: Date, now: Date = Date()) {
    guard let integrations = IntegrationFileReader.openIntegrations(in: applicationSupport,
                                                                    appDirectoryName: AppletWire.hostDirectoryName) else { return }
    defer { close(integrations) }
    guard let outbox = IntegrationFileReader.openChildDirectory("outbox", of: integrations) else { return }
    defer { close(outbox) }
    guard let path = Self.path(of: outbox),
          let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return }
    // A delayed click must not paste into a different app after wake or
    // re-enabling the integration. Expire deduplication state with the click.
    let cutoff = max(since, now.addingTimeInterval(-30))
    processed = processed.filter { $0.value >= cutoff }
    for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
      process(name, in: outbox, since: cutoff, now: now)
    }
  }

  private func process(_ name: String, in outbox: Int32, since: Date, now: Date) {
    guard let data = IntegrationFileReader.readFile(name, from: outbox, limit: 16 * 1024, singleLink: true),
          let submission = Self.decode(data),
          name == submission.id + ".json", unlinkat(outbox, name, 0) == 0,
          submission.submittedAt >= since, submission.submittedAt <= now,
          processed[submission.id] == nil else { return }
    processed[submission.id] = submission.submittedAt
    perform(submission.actionID)
  }

  static func decode(_ data: Data) -> Submission? {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let submission = try? decoder.decode(Submission.self, from: data),
          submission.version == 1,
          submission.sourceID == AppletWire.sourceID,
          UUID(uuidString: submission.id) != nil,
          IntegrationValues.isValidID(submission.actionID) else { return nil }
    return submission
  }

  /// Resolves an open descriptor's path so directory enumeration stays on the
  /// same no-follow directory the caller validated.
  static func path(of directory: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard fcntl(directory, F_GETPATH, &buffer) >= 0 else { return nil }
    return String(cString: buffer)
  }
}
