import Foundation
import XCTest
@testable import Maccy

@MainActor
final class AppletIntegrationTests: XCTestCase {
  func testAppletRowProtocolAndBounds() throws {
    let valid = """
    {"version":1,"text":"Demo","items":[
      {"type":"link","title":" Docs ą ","url":" https://example.org/ ","icon":null},
      {"type":"separator","title":0,"url":false,"icon":{"symbol":"star.fill"}},
      {"type":"label","title":"Status","url":true,"icon":{"symbol":"star.fill"}},
      {"type":"label","title":"No icon","icon":{"asset":"../forbidden"}},
      {"type":"link","title":"News","url":"https://example.org/news","icon":{"asset":"news"}},
      {"type":"form","id":"ticket","title":"Ticket","fields":[{"id":"summary","title":"Summary","type":"text"}],"icon":{"symbol":"doc.text"}}
    ]}
    """
    let rows = try XCTUnwrap(AppletDocument.decode(Data(valid.utf8))).items
    XCTAssertEqual(rows.count, 6)
    XCTAssertEqual(rows[0], .link(" Docs ą ", try XCTUnwrap(URL(string: "https://example.org/"))))
    XCTAssertEqual(rows[1], .separator)
    guard case .label("Status", let symbol) = rows[2], case .link("News", _, let asset) = rows[4] else {
      return XCTFail("Missing applet rows")
    }
    XCTAssertEqual(symbol?.symbol, "star.fill")
    XCTAssertEqual(rows[3], .label("No icon"))
    XCTAssertEqual(asset?.asset, "news")
    guard case .form(let form, let icon)? = rows.last else { return XCTFail("Expected a form from the shared v1 fixture") }
    XCTAssertEqual(form.id, "ticket")
    XCTAssertEqual(icon?.symbol, "doc.text")
    XCTAssertEqual(AppletDocument.decode(Data(#"{"version":1,"text":"Demo","items":[{"type":"separator"}]}"#.utf8))?.items, [.separator])
    XCTAssertEqual(AppletDocument.decode(Data(#"{"version":1,"text":"Demo","items":[]}"#.utf8))?.items, [])
    let invalid = [
      #"{"version":2,"text":"Demo","items":[]}"#,
      #"{"version":1,"text":"Demo","items":[{"type":"script","title":"Run"}]}"#,
      #"{"version":1,"text":"Demo","items":[{"type":"label","title":"Valid sibling"},{"type":"form","title":"Incomplete form"}]}"#,
      #"{"version":1,"text":"Demo","items":[{"type":"label","title":""}]}"#,
      #"{"version":1,"text":"Demo","items":[{"type":"link","title":"Docs","url":"https://example.org/%xx"}]}"#,
      #"{"version":1,"text":"Demo","items":[{"type":"link","title":"Docs","url":"https://host%2e%2fexample.org/"}]}"#,
      #"{"version":1,"text":"Demo","items":[{"type":"link","title":"Docs","url":"https://user@example.org/"}]}"#,
      #"{"version":1,"text":"Demo","items":[{"type":"link","title":"Docs","url":"file:///tmp/x"}]}"#,
      "{\"version\":1,\"text\":\"Demo\",\"items\":["
        + Array(repeating: "{\"type\":\"separator\"}", count: MenuSourceDocument.maximumRows + 1).joined(separator: ",")
        + "]}"
    ]
    for source in invalid {
      XCTAssertNil(AppletDocument.decode(Data(source.utf8)), source)
    }
    XCTAssertNil(AppletDocument.decode(try XCTUnwrap(valid.data(using: .utf16LittleEndian))))
    XCTAssertNil(AppletDocument.decode(Data([0xff, 0xfe])))
    let data = Data(valid.utf8)
    var padded = data
    padded.append(Data(repeating: 0x20, count: AppletDocument.maximumBytes - data.count))
    XCTAssertNotNil(AppletDocument.decode(padded))
    padded.append(0x20)
    XCTAssertNil(AppletDocument.decode(padded))
    for id in ["", "-", "-test", "UPPER", "../source", "demo.json", "ż", String(repeating: "x", count: 65)] {
      XCTAssertFalse(IntegrationValues.isValidID(id))
    }
    XCTAssertTrue(IntegrationValues.isValidID("0-project"))
  }

  func testAppletEventUsesItsOwnNamespaceAndOnlySendsOnSelection() async throws {
    let root = temporaryDirectory()
    let integration = root.appendingPathComponent("MaccyXT/Integrations")
    try FileManager.default.createDirectory(at: integration, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let document = Data(#"{"version":1,"text":"Ready","items":[{"type":"button","title":"Start","actionID":"start"}]}"#.utf8)
    XCTAssertNil(AppletDocument.menuID("applet:../demo"))
    let ref = "applet:demo"
    XCTAssertEqual(AppletDocument.menuID(ref), "demo")
    let rows = try XCTUnwrap(AppletDocument.decode(document)).menuItems
    guard case .button("Start", let action, _)? = rows.first else { return XCTFail("Missing applet button") }
    XCTAssertEqual(action, "start")
    let outbox = integration.appendingPathComponent("outbox")
    XCTAssertFalse(FileManager.default.fileExists(atPath: outbox.path))
    let sent = await AppletEvent.send(sourceID: ref, actionID: action, appDirectoryName: "MaccyXT", applicationSupport: root)
    XCTAssertTrue(sent)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outbox.path).count, 1)
  }

  // MARK: - Published document

  func testDocumentIsAValidAppletWithSectionsAndHostActions() throws {
    let publisher = AppletPublisher(applicationSupport: temporaryDirectory())
    let snapshot = AppletPublisher.Snapshot(
      history: [.init(title: "Recent text", actionID: "paste-history-\(UUID().uuidString.lowercased())")],
      pinned: [.init(title: "Pinned text", actionID: "paste-pinned-\(UUID().uuidString.lowercased())")],
      snippets: [.init(title: "Signature", actionID: "snippet-\(UUID().uuidString.lowercased())")],
      scripts: [.init(title: "Uppercase", actionID: "script-\(UUID().uuidString.lowercased())")],
      shortcuts: [.init(title: "Morning routine", actionID: "shortcut-\(UUID().uuidString.lowercased())")]
    )
    let data = try publisher.document(snapshot: snapshot)
    let document = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(document["version"] as? Int, 1)
    XCTAssertEqual(document["text"] as? String, String(format: String(localized: "Applet Item Count"), 2))
    let items = try XCTUnwrap(document["items"] as? [[String: Any]])
    let buttons = items.filter { $0["type"] as? String == "button" }
    XCTAssertEqual(buttons.compactMap { $0["title"] as? String },
                   ["Recent text", "Pinned text", "Signature", "Uppercase", "Morning routine",
                    String(localized: "Applet Open History"), String(localized: "Quick Search"),
                    String(localized: "Applet Settings")])
    let labels = items.filter { $0["type"] as? String == "label" }.compactMap { $0["title"] as? String }
    XCTAssertEqual(labels, [String(localized: "Applet History"), String(localized: "Applet Pinned"),
                            String(localized: "Snippets"), String(localized: "Scripts"), String(localized: "Applet Shortcuts")])
    for button in buttons {
      let id = try XCTUnwrap(button["actionID"] as? String)
      XCTAssertTrue(IntegrationValues.isValidID(id), id)
    }
    XCTAssertLessThanOrEqual(items.count, MenuSourceDocument.maximumRows)
  }

  func testFullSnapshotFitsStudioAndKeepsEverySectionAndHostAction() throws {
    let publisher = AppletPublisher(applicationSupport: temporaryDirectory())
    func rows(_ kind: String, _ count: Int) -> [AppletPublisher.Row] {
      (0..<count).map { .init(title: "\(kind) \($0)", actionID: "\(kind)-\($0)") }
    }
    let snapshot = AppletPublisher.Snapshot(
      history: rows("paste-history", AppletPublisher.maximumHistoryRows),
      pinned: rows("paste-pinned", AppletPublisher.maximumPinnedRows),
      snippets: rows("snippet", AppletPublisher.maximumSnippetRows),
      scripts: rows("script", AppletPublisher.maximumScriptRows),
      shortcuts: rows("shortcut", AppletPublisher.maximumShortcutRows)
    )
    let decoded = try XCTUnwrap(AppletDocument.decode(publisher.document(snapshot: snapshot)))
    XCTAssertEqual(decoded.items.count, MenuSourceDocument.maximumRows)
    let actions = decoded.menuItems.compactMap { row -> String? in
      if case .button(_, let id, _) = row { return id }
      return nil
    }
    for kind in ["paste-history", "paste-pinned", "snippet", "script", "shortcut"] {
      XCTAssertTrue(actions.contains(kind + "-0"))
    }
    XCTAssertTrue(Set(AppletAction.allCases.map(\.rawValue)).isSubset(of: actions))
  }

  func testEmptySnapshotStillOffersHostActions() throws {
    let publisher = AppletPublisher(applicationSupport: temporaryDirectory())
    let data = try publisher.document(snapshot: AppletPublisher.Snapshot())
    let document = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(document["text"] as? String, "MaccyXT")
    let items = try XCTUnwrap(document["items"] as? [[String: Any]])
    XCTAssertEqual(items.count, 3)
  }

  func testTitlesAreSingleLineAndBoundedInUTF8() {
    let long = String(repeating: "ż", count: 200)
    let value = AppletPublisher.singleLine("first\nsecond\tthird \(long)")
    XCTAssertFalse(value.contains("\n"))
    XCTAssertFalse(value.contains("\t"))
    XCTAssertTrue(value.hasPrefix("first second third "))
    XCTAssertLessThanOrEqual(value.utf8.count, 120)
    XCTAssertEqual(AppletPublisher.singleLine("  \n  "), "")
  }

  func testPublishWritesTheDocumentAndRemovalDeletesIt() throws {
    let support = temporaryDirectory()
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: support) }
    let publisher = AppletPublisher(applicationSupport: support)
    let snapshot = AppletPublisher.Snapshot(history: [.init(title: "One", actionID: "paste-history-0")])
    try publisher.publish(snapshot: snapshot)
    let file = support.appendingPathComponent("MenuBar Studio/Integrations/applets/maccyxt.json")
    XCTAssertEqual(try Data(contentsOf: file), try publisher.document(snapshot: snapshot))
    // The consumer is the same shared parser MenuBar Studio runs.
    let integrations = try XCTUnwrap(IntegrationFileReader.openIntegrations(
      in: support, appDirectoryName: "MenuBar Studio", strictRoot: true))
    defer { close(integrations) }
    let document = try XCTUnwrap(AppletDocument.read("maccyxt", from: integrations))
    XCTAssertTrue(document.menuItems.contains {
      if case .button(let title, let actionID, _) = $0 {
        return title == String(localized: "Applet Open History") && actionID == "open-history"
      }
      return false
    })
    // Unchanged content is not rewritten.
    let firstWrite = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
    try publisher.publish(snapshot: snapshot)
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, firstWrite)
    XCTAssertTrue(publisher.publishedActionIDs.contains("open-history"))
    AppletPublisher(applicationSupport: support).stop()
    XCTAssertEqual(try Data(contentsOf: file), try publisher.document(snapshot: snapshot))
    publisher.stop()
    XCTAssertTrue(publisher.publishedActionIDs.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }

  func testHostIsIsolatedAndRepeatedScansWritesAndRemovalsCloseDescriptors() throws {
    XCTAssertTrue(AppDelegate.isTesting)
    XCTAssertNotEqual(AppletWire.applicationSupport, .applicationSupportDirectory)
    XCTAssertFalse(AppletActionHandler.shared.perform("open-history"))
    let support = temporaryDirectory()
    let outbox = support.appendingPathComponent("MenuBar Studio/Integrations/outbox")
    try FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: support) }
    let publisher = AppletPublisher(applicationSupport: support)
    let observer = AppletOutboxObserver(applicationSupport: support) { _ in XCTFail("No pending action") }
    func openDescriptors() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count }
    let before = try openDescriptors()
    for index in 0..<20 {
      try publisher.publish(snapshot: .init(history: [.init(title: "\(index)", actionID: "row-\(index)")]))
      observer.scan(since: Date())
      publisher.stop()
    }
    try FileManager.default.removeItem(at: outbox)
    for _ in 0..<20 { observer.scan(since: Date()) }
    XCTAssertLessThanOrEqual(try openDescriptors(), before + 3)
  }

  // MARK: - Outbox

  func testOutboxConsumesFreshClicksOnceAndDoesNotTouchOtherProducers() throws {
    let support = temporaryDirectory()
    let outbox = support.appendingPathComponent("MenuBar Studio/Integrations/outbox")
    try FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: support) }
    var actions: [String] = []
    let observer = AppletOutboxObserver(applicationSupport: support) { actions.append($0) }
    let id = UUID().uuidString.lowercased()
    let click = submission(source: AppletWire.sourceID, action: "open-history", id: id)
    let url = outbox.appendingPathComponent(id + ".json")
    let timestamp = try XCTUnwrap(AppletOutboxObserver.decode(click)).submittedAt
    let foreignID = UUID().uuidString.lowercased()
    let foreign = outbox.appendingPathComponent(foreignID + ".json")
    try submission(source: "applet:other", action: "open-history", id: foreignID).write(to: foreign)
    for _ in 0..<2 {
      try click.write(to: url)
      observer.scan(since: timestamp, now: timestamp.addingTimeInterval(1))
      XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
    let staleID = UUID().uuidString.lowercased()
    try submission(source: AppletWire.sourceID, action: "open-settings", id: staleID)
      .write(to: outbox.appendingPathComponent(staleID + ".json"))
    observer.scan(since: timestamp, now: timestamp.addingTimeInterval(60))
    XCTAssertEqual(actions, ["open-history"])
    XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
  }

  func testOutboxAcceptsOnlyMaccyXTSubmissions() throws {
    let valid = submission(source: "applet:maccyxt", action: "open-history")
    let decoded = try XCTUnwrap(AppletOutboxObserver.decode(valid))
    XCTAssertEqual(decoded.actionID, "open-history")
    for invalid in [
      submission(source: "applet:other", action: "open-history"),
      submission(source: "applet:maccyxt", action: ""),
      submission(source: "applet:maccyxt", action: String(repeating: "a", count: 65)),
      submission(source: "applet:maccyxt", action: "open-history", version: 2),
      submission(source: "applet:maccyxt", action: "open-history", id: "not-a-uuid")
    ] {
      XCTAssertNil(AppletOutboxObserver.decode(invalid), String(decoding: invalid, as: UTF8.self))
    }
  }

  // MARK: - Action IDs

  func testHistoryActionFollowsIdentityAndRejectsRemovedOrRepinnedRows() throws {
    let selected = HistoryItemDecorator(HistoryItem())
    selected.title = "Selected"
    let other = HistoryItemDecorator(HistoryItem())
    XCTAssertNil(AppletPublisher.historyRow(other))
    for pinned in [false, true] {
      selected.item.pin = pinned ? "p" : nil
      let row = try XCTUnwrap(AppletPublisher.historyRow(selected))
      let (kind, value) = try XCTUnwrap(AppletActionHandler.split(row.actionID))
      XCTAssertEqual(kind, pinned ? "paste-pinned" : "paste-history")
      XCTAssertTrue(AppletActionHandler.historyItem(kind: kind, value: value, in: [other, selected]) === selected.item)
      XCTAssertNil(AppletActionHandler.historyItem(kind: kind, value: value, in: [other]))
      XCTAssertNil(AppletActionHandler.historyItem(kind: kind, value: "0", in: [selected]))
      selected.item.pin = pinned ? nil : "p"
      XCTAssertNil(AppletActionHandler.historyItem(kind: kind, value: value, in: [selected]))
    }
  }

  func testActionIDsPreserveUUIDsAndRejectUnknownKinds() {
    let id = UUID().uuidString.lowercased()
    let split = AppletActionHandler.split("snippet-\(id)")
    XCTAssertEqual(split?.kind, "snippet")
    XCTAssertEqual(split?.value, id)
    XCTAssertNil(AppletActionHandler.split("nohyphen"))
    XCTAssertNil(AppletActionHandler.split("-value"))
    XCTAssertNil(AppletActionHandler.split("kind-"))
  }

  // MARK: - Helpers

  private func temporaryDirectory() -> URL {
    // strictRoot integration reads reject symlinked components, and the system
    // temporary directory lives under /var -> /private/var.
    let temporary = FileManager.default.temporaryDirectory.path
    let resolved = temporary.hasPrefix("/var/") ? "/private" + temporary : temporary
    return URL(fileURLWithPath: resolved).appendingPathComponent(UUID().uuidString, isDirectory: true)
  }

  private func submission(source: String, action: String, version: Int = 1,
                          id: String = UUID().uuidString.lowercased()) -> Data {
    let payload: [String: Any] = [
      "version": version,
      "id": id,
      "sourceID": source,
      "actionID": action,
      "submittedAt": "2026-12-10T12:00:00Z"
    ]
    return try! JSONSerialization.data(withJSONObject: payload)
  }
}
