import AppKit
import SwiftUI
import XCTest
@testable import Maccy

final class IgnoreSettingsTests: XCTestCase {
  @MainActor
  func testPreferencesLayoutSnapshotsUseIsolatedFixtures() throws {
    XCTAssertTrue(AppDelegate.isTesting)
    let appearance = AppearanceSettingsPane(viewportHeight: 325)
      .environment(\.preferencesWidth, 620)
      .environment(\.locale, Locale(identifier: "pl"))
      .frame(width: 620, height: 325)
    try attachPreferencesSnapshot(appearance, appearance: .aqua, named: "preferences-appearance-compact")

    let editor = PreferencesEditor(title: "Script Command", width: 430, contentHeight: 125) {
      Form {
        TextField("Name", text: .constant("Fixture Command"))
        TextField("Executable", text: .constant("/example/tool"))
        LabeledContent("Arguments") {
          TextEditor(text: .constant("--example")).frame(height: 75)
        }
      }
      .formStyle(.columns)
      Text("One argument per line. Commands run directly without a shell; pipes and redirections are not interpreted.")
        .font(.caption)
        .foregroundStyle(.secondary)
    } actions: {
      Button("Cancel") {}
      Button("Save") {}.keyboardShortcut(.defaultAction)
    }
    try attachPreferencesSnapshot(editor, appearance: .darkAqua, named: "preferences-editor-compact-dark")
    let welcome = OnboardingView(onFinish: {})
      .environment(\.locale, Locale(identifier: "pl"))
      .frame(width: 480, height: 360)
    try attachPreferencesSnapshot(welcome, appearance: .aqua, named: "onboarding-compact")
  }

  @MainActor
  private func attachPreferencesSnapshot(
    _ view: some View,
    appearance: NSAppearance.Name,
    named name: String
  ) throws {
    let hostingView = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
    hostingView.appearance = NSAppearance(named: appearance)
    let size = hostingView.fittingSize
    XCTAssertGreaterThan(size.width, 0)
    XCTAssertGreaterThan(size.height, 0)
    let bounds = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds))
    withExtendedLifetime(window) {
      hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
    }
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    XCTAssertGreaterThan(png.count, 1_024)
    let snapshot = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
    snapshot.name = name
    snapshot.lifetime = .keepAlways
    add(snapshot)
  }

  @MainActor
  func testStorageTogglesReadPartialGroupsWithoutWritingAndPreserveOtherTypes() {
    let custom = NSPasteboard.PasteboardType("example.custom-type")
    var stored: Set<NSPasteboard.PasteboardType> = [.png, .string, custom]
    var writes = 0
    let types = Binding(get: { stored }, set: { stored = $0; writes += 1 })
    let images = StorageSettingsPane.enabledBinding(for: .images, in: types)
    XCTAssertFalse(images.wrappedValue)
    XCTAssertEqual(writes, 0)
    images.wrappedValue = true
    XCTAssertTrue(images.wrappedValue)
    images.wrappedValue = true
    XCTAssertEqual(writes, 1)
    images.wrappedValue = false
    XCTAssertEqual(stored, [.string, custom])
    XCTAssertEqual(writes, 2)
  }

  func testStorageSizeCountsDatabaseAndVisiblePayloadsOnly() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let payloads = root.appendingPathComponent("payloads")
    try FileManager.default.createDirectory(at: payloads, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("database")
    let empty = await Storage.formattedSize(database: nil, directory: payloads)
    XCTAssertEqual(empty, "")
    try Data(count: 1024).write(to: database)
    try Data(count: 2048).write(to: payloads.appendingPathComponent("one"))
    try Data(count: 4096).write(to: payloads.appendingPathComponent(".hidden"))
    let size = await Storage.formattedSize(database: database, directory: payloads)
    XCTAssertEqual(size, ByteCountFormatter().string(fromByteCount: 3072))
  }

  func testLocalizedShellExamplesUseTheForkPreferencesDomain() throws {
    let bundle = Bundle.main
    let identifier = try XCTUnwrap(bundle.bundleIdentifier)
    XCTAssertEqual(identifier, "xyz.raszkiewicz.MaccyExtended")
    for localization in bundle.localizations {
      guard let url = bundle.url(forResource: "AdvancedSettings", withExtension: "strings",
                                 subdirectory: nil, localization: localization) else { continue }
      let values = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url),
                                format: nil) as? [String: String])
      for key in ["TurnOffShellScript", "TurnOffNextShellScript"] {
        guard let script = values[key], !script.isEmpty else { continue }
        XCTAssertTrue(script.contains("defaults write \(identifier) "), "\(localization): \(key)")
        XCTAssertFalse(script.contains("org.p0deje.Maccy"), "\(localization): \(key)")
      }
    }
  }

  func testSubmissionPreservesUneditedAndEmptyValues() {
    let types: Set<String> = ["private.first", "private.second"]
    XCTAssertEqual(IgnorePasteboardTypesSettingsView.replacing("private.first", with: nil, in: types), types)
    XCTAssertEqual(IgnorePasteboardTypesSettingsView.replacing("private.first", with: "", in: types), types)
    XCTAssertEqual(IgnorePasteboardTypesSettingsView.replacing("private.first", with: "private.first", in: types), types)
    XCTAssertEqual(IgnorePasteboardTypesSettingsView.replacing("removed", with: "replacement", in: types), types)
  }

  func testSubmissionReplacesOnlyItsOwnRowAndDeduplicates() {
    let types: Set<String> = ["private.first", "private.second"]
    XCTAssertEqual(IgnorePasteboardTypesSettingsView.replacing("private.first", with: "new.type", in: types),
                   ["new.type", "private.second"])
    XCTAssertEqual(IgnorePasteboardTypesSettingsView.replacing("private.first", with: "private.second", in: types),
                   ["private.second"])
  }

  func testRegexSubmissionAppendsReplacementAndPreservesOtherOrder() {
    let regexps = ["^first$", "^second$", "^third$"]
    XCTAssertEqual(IgnoreRegexpsSettingsView.replacing("^second$", with: "^new$", in: regexps),
                   ["^first$", "^third$", "^new$"])
    XCTAssertEqual(IgnoreRegexpsSettingsView.replacing("^second$", with: "^second$", in: regexps),
                   ["^first$", "^third$", "^second$"])
  }

  func testRegexSubmissionKeepsExistingReplacementInPlace() {
    let regexps = ["^first$", "^second$", "^third$"]
    XCTAssertEqual(IgnoreRegexpsSettingsView.replacing("^second$", with: "^first$", in: regexps),
                   ["^first$", "^third$"])
  }
}
