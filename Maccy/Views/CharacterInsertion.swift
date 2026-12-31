import AppKit
import Carbon
import Darwin
import OSLog
import Security

/// Type directly into the original application without changing the clipboard.
@MainActor
enum CharacterInsertion {
  private static var pending: Task<Void, Never>?

  static func insert(_ text: String, target: NSRunningApplication?, closePopup: () -> Void) {
    guard !AppDelegate.isTesting, pending == nil else { return }
    guard let target, !target.isTerminated, target.processIdentifier != getpid(),
          !text.isEmpty, text.utf8.count <= 1024, !IsSecureEventInputEnabled() else { return }

    let activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
    guard activePID == getpid() || activePID == target.processIdentifier else { return }
    closePopup()
    pending = Task(priority: .userInitiated) { @MainActor in
      defer { pending = nil }
      guard await waitForTarget(target) else {
        show("The target application has no available text session.")
        return
      }
      guard !Task.isCancelled, !target.isTerminated, !IsSecureEventInputEnabled(),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else { return }
      Clipboard.shared.forceInsert(text, targetApplication: target, requireCurrentFocus: true)
    }
  }

  private static func show(_ message: String.LocalizationValue) {
    AppState.shared.appDelegate?.showToast(String(localized: message))
  }

  private static func waitForTarget(_ target: NSRunningApplication) async -> Bool {
    let workspace = NSWorkspace.shared
    let frontmost = { workspace.frontmostApplication?.processIdentifier }
    if frontmost() == target.processIdentifier { return true }
    guard frontmost() == getpid() else { return false }

    let (activations, continuation) = AsyncStream<pid_t>.makeStream()
    let center = workspace.notificationCenter
    let observer = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                      object: nil, queue: nil) { notification in
      if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
        continuation.yield(app.processIdentifier)
      }
    }
    let timeout = Task {
      do { try await Task.sleep(for: .milliseconds(480)) } catch { return }
      continuation.finish()
    }
    defer {
      timeout.cancel()
      center.removeObserver(observer)
      continuation.finish()
    }
    // Cover activation between the first check and subscription.
    if frontmost() == target.processIdentifier { return true }
    guard frontmost() == getpid() else { return false }
    for await pid in activations {
      if pid == target.processIdentifier { return frontmost() == pid }
      if pid != getpid() { return false }
    }
    return false
  }
}

struct PickerInsertionRequest: Encodable {
  let pid: Int32
  let bundleID: String
  let text: String

  func encoded() -> Data? {
    guard pid > 0, !bundleID.isEmpty, !text.isEmpty, text.utf8.count <= 1024,
          let data = try? JSONEncoder().encode(self), data.count <= 4096 else { return nil }
    return data
  }
}

private struct PickerInsertionSocket: Sendable {
  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "xyz.raszkiewicz.MaccyExtended",
    category: "EmojiInput"
  )
  let fd: Int32
  let path: String

  static func listen() -> Self? {
    let path = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("maccyxt-imk-v1-\(getpid()).sock").path
    var address = sockaddr_un()
    let bytes = Array(path.utf8CString)
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    let length = socklen_t(address.sun_len)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
    }
    guard bound == 0 else { close(fd); return nil }
    let listener = Self(fd: fd, path: path)
    guard Darwin.listen(fd, 1) == 0 else { listener.remove(); return nil }
    return listener
  }

  func remove() {
    close(fd)
    unlink(path)
  }

  enum Result: Sendable { case noConnection, failed, dispatched }

  func offer(_ request: Data) -> Result {
    var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let ready = poll(&descriptor, 1, 650)
    if ready == 0 {
      Self.logger.error("Emoji Input did not connect")
      return .noConnection
    }
    guard ready == 1, descriptor.revents & Int16(POLLIN) != 0 else { return .failed }
    let peer = accept(fd, nil, nil)
    guard peer >= 0 else { return .failed }
    defer { close(peer) }
    guard Self.isSignedHelper(peer) else {
      Self.logger.error("Emoji Input peer identity could not be verified")
      return .failed
    }
    var one: Int32 = 1
    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    guard setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0,
          setsockopt(peer, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
          setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
      return .failed
    }
    let written = request.withUnsafeBytes { bytes in
      guard let base = bytes.baseAddress else { return false }
      var offset = 0
      while offset < bytes.count {
        let count = send(peer, base.advanced(by: offset), bytes.count - offset, 0)
        guard count > 0 else { return false }
        offset += count
      }
      return true
    }
    guard written, shutdown(peer, SHUT_WR) == 0 else {
      Self.logger.error("Emoji Input request could not be sent")
      return .failed
    }
    var reply: UInt8 = 0
    guard recv(peer, &reply, 1, 0) == 1 else {
      Self.logger.error("Emoji Input closed or timed out before acknowledging the request")
      return .failed
    }
    if reply != 49 { Self.logger.error("Emoji Input did not dispatch to the target text session") }
    return reply == 49 ? .dispatched : .failed
  }

  private static func isSignedHelper(_ peer: Int32) -> Bool {
    var uid: uid_t = 0
    var gid: gid_t = 0
    var token = audit_token_t()
    var size = socklen_t(MemoryLayout<audit_token_t>.size)
    guard getpeereid(peer, &uid, &gid) == 0, uid == geteuid(),
          getsockopt(peer, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
          size == MemoryLayout<audit_token_t>.size else { return false }
    let tokenData = withUnsafeBytes(of: &token) { Data($0) }
    let attrs = [kSecGuestAttributeAudit as String: tokenData] as CFDictionary
    var code: SecCode?
    let flags = SecCSFlags()
    guard let requirement = EmojiInputSource.requirement,
          SecCodeCopyGuestWithAttributes(nil, attrs, flags, &code) == errSecSuccess,
          let code else { return false }
    return SecCodeCheckValidity(code, flags, requirement) == errSecSuccess
  }
}
