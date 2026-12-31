import AppKit
import XCTest
@testable import Maccy

@MainActor
final class PreferencesWindowTests: XCTestCase {
  func testSettingsOpenOnRequestAndReuseWindowAndTabs() async throws {
    let toolbarID = NSToolbar.Identifier("MaccyXT.Preferences")
    func preferencesWindow() -> NSWindow? {
      NSApp.windows.first { $0.toolbar?.identifier == toolbarID }
    }
    XCTAssertNotEqual(preferencesWindow()?.isVisible, true, "Settings must stay hidden at startup")
    AppState.shared.openPreferences(pane: .snippets)
    let window = try XCTUnwrap(preferencesWindow())
    defer { window.close() }
    let toolbar = try XCTUnwrap(window.toolbar)
    XCTAssertTrue(window.isVisible)
    XCTAssertEqual(window.toolbarStyle, .preference)
    XCTAssertEqual(toolbar.selectedItemIdentifier, PreferencesPaneIdentifier.snippets)

    let tabs = toolbar.items.filter { $0.action != nil }
    XCTAssertEqual(tabs.count, 9)
    XCTAssertTrue(tabs.allSatisfy { $0.image != nil })
    for tab in tabs {
      let action = try XCTUnwrap(tab.action)
      XCTAssertTrue(NSApp.sendAction(action, to: tab.target, from: tab))
      XCTAssertEqual(toolbar.selectedItemIdentifier, tab.itemIdentifier)
    }

    AppState.shared.openPreferences(pane: .general)
    try await Task.sleep(for: .milliseconds(150))
    let frame = try XCTUnwrap(window.contentView?.superview)
    frame.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
    frame.cacheDisplay(in: frame.bounds, to: bitmap)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
    attachment.name = "maccyxt-settings-window"
    attachment.lifetime = .keepAlways
    add(attachment)

    window.close()
    XCTAssertFalse(window.isVisible)
    AppState.shared.openPreferences()
    XCTAssertTrue(preferencesWindow() === window)
    XCTAssertTrue(window.isVisible)
    XCTAssertEqual(toolbar.selectedItemIdentifier, PreferencesPaneIdentifier.general)
  }
}
