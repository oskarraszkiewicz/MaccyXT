import AppKit
import Defaults
import Observation
import SwiftUI
import XCTest
@testable import Maccy

@MainActor
final class HistoryRowVisibilityTests: XCTestCase {
  func testOpenInApplicationMenuItemHasIcon() throws {
    guard #available(macOS 14.4, *) else { throw XCTSkip("NSHostingMenu requires macOS 14.4") }
    let menu = NSHostingMenu(rootView: Menu("Open In") {
      OpenInApplicationButton(application: Bundle.main.bundleURL) {}
    })
    menu.update()
    let submenu = try XCTUnwrap(menu.items.first?.submenu)
    submenu.update()
    let item = try XCTUnwrap(submenu.items.first)
    XCTAssertFalse(item.title.isEmpty)
    XCTAssertFalse(item.title.lowercased().hasSuffix(".app"))
    let icon = try XCTUnwrap(item.image)
    XCTAssertEqual(icon.size, NSSize(width: 16, height: 16))
    XCTAssertFalse(icon.isTemplate)
    #if compiler(>=6.4)
    if #available(macOS 27, *) {
      XCTAssertEqual(item.preferredImageVisibility, .visible)
    }
    #endif
  }

  func testPopupBoundsFitNegativeOriginDisplayWithoutLosingTopAnchor() {
    let visible = NSRect(x: -1280, y: 80, width: 1280, height: 720)
    let desiredSize = NSSize(width: 520, height: 360)
    let anchor = NSPoint(x: -700, y: 600)
    let fitted = PopupPosition.fitted(desiredSize, in: visible) {
      NSPoint(x: anchor.x, y: anchor.y - $0.height)
    }

    XCTAssertEqual(fitted.size, desiredSize)
    XCTAssertEqual(fitted.minX, anchor.x)
    XCTAssertEqual(fitted.maxY, anchor.y)
    XCTAssertTrue(visible.contains(fitted))
  }

  func testOversizedPopupAndSavedFrameFitTargetDisplay() {
    let secondary = NSRect(x: -800, y: 40, width: 800, height: 520)
    let primary = NSRect(x: 0, y: 40, width: 1600, height: 900)
    let saved = NSRect(x: -720, y: 20, width: 1000, height: 700)
    XCTAssertEqual(PopupPosition.overlappingScreenIndex(for: saved, visibleFrames: [primary, secondary]), 1)
    XCTAssertNil(PopupPosition.overlappingScreenIndex(for: saved.offsetBy(dx: 4_000, dy: 0),
                                                       visibleFrames: [primary, secondary]))
    let fitted = PopupPosition.fitted(saved.size, in: secondary) { _ in saved.origin }
    XCTAssertEqual(fitted, secondary)
  }

  func testHostedHistoryAndQuickSearchLayoutSnapshots() async throws {
    guard AppDelegate.isTesting else {
      XCTFail("The popup snapshot fixture requires isolated test preferences and storage")
      return
    }

    let appState = AppState.shared
    let popup = appState.popup
    let previousHistory = appState.history
    let previousFooter = appState.footer
    let previousNavigator = appState.navigator
    let previousMode = appState.quickSearchOnlyMode
    let previousPreviewState = appState.preview.state
    let previousResults = appState.quickSearch.results
    let previousIndex = appState.quickSearch.selectedResultIndex
    let previousContext = appState.quickSearch.contextMenuResult
    let previousMetrics = (
      popup.headerHeight, popup.extraTopHeight, popup.extraBottomHeight, popup.footerHeight, popup.needsResize
    )
    let previousVisibility = (Defaults[.showSearch], Defaults[.showFooter], Defaults[.searchVisibility])
    defer {
      appState.history = previousHistory
      appState.footer = previousFooter
      appState.navigator = previousNavigator
      appState.quickSearchOnlyMode = previousMode
      appState.preview.state = previousPreviewState
      appState.quickSearch.results = previousResults
      appState.quickSearch.selectedResultIndex = previousIndex
      appState.quickSearch.contextMenuResult = previousContext
      (popup.headerHeight, popup.extraTopHeight, popup.extraBottomHeight, popup.footerHeight, popup.needsResize) =
        previousMetrics
      (Defaults[.showSearch], Defaults[.showFooter], Defaults[.searchVisibility]) = previousVisibility
    }

    Defaults[.showSearch] = true
    Defaults[.showFooter] = true
    Defaults[.searchVisibility] = .always
    let history = History(observePreferences: false)
    let footer = Footer()
    history.items = ["Meeting notes (sample)", "Design draft (sample)", "A third sample clipboard entry"].map { title in
      let item = HistoryItem(contents: [
        HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data(title.utf8))
      ])
      item.title = title
      return HistoryItemDecorator(item)
    }
    history.items.first?.selectionIndex = 0
    appState.history = history
    appState.footer = footer
    appState.navigator = NavigationManager(history: history, footer: footer)
    appState.quickSearchOnlyMode = false
    appState.preview.state = .closed
    appState.quickSearch.results = []
    appState.quickSearch.selectedResultIndex = nil
    appState.quickSearch.contextMenuResult = nil
    popup.needsResize = false
    popup.headerHeight = 0
    popup.footerHeight = 0
    try await attachPopupSnapshot(appState, width: appState.preview.contentWidth, named: "maccyxt-history-layout")

    appState.quickSearchOnlyMode = true
    appState.quickSearch.results = [
      .init(category: .calculation, title: "42", subtitle: "Calculator",
            icon: NSImage(systemSymbolName: "function", accessibilityDescription: nil), action: .copy("42")),
      .init(category: .snippet, title: "Example snippet", subtitle: "Synthetic search result",
            icon: NSImage(systemSymbolName: "text.quote", accessibilityDescription: nil), action: .copy("Example"))
    ]
    appState.quickSearch.selectedResultIndex = 0
    popup.headerHeight = 0
    popup.footerHeight = 0
    try await attachPopupSnapshot(appState, width: 340, named: "maccyxt-quick-search-layout")
  }

  private func attachPopupSnapshot(_ appState: AppState, width: CGFloat, named name: String) async throws {
    let frame = NSRect(x: 0, y: 0, width: width, height: 300)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: PopupSnapshotHost(appState: appState))
    host.appearance = NSAppearance(named: .darkAqua)
    host.frame = frame
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }

    let hasFooter = !appState.quickSearchOnlyMode
    let settled = await waitForLayout(host, window: window) {
      appState.popup.headerHeight > 0 && (!hasFooter || appState.popup.footerHeight > 0)
    }
    XCTAssertTrue(settled)
    let top = appState.popup.headerHeight
    let bottom = appState.popup.footerHeight
    XCTAssertGreaterThan(top, Popup.verticalPadding)
    XCTAssertEqual(bottom > 0, hasFooter)
    XCTAssertGreaterThanOrEqual(host.bounds.height - top - bottom, 3 * Popup.itemHeight)
    XCTAssertEqual(host.bounds.size, frame.size)
    XCTAssertFalse(window.isVisible, "A snapshot must not show or focus an application window")

    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    XCTAssertGreaterThan(data.count, 1_024)
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testClosedPanelReleasesHostingGraphAndDecodedImages() async throws {
    let previousSize = Defaults[.windowSize]
    defer { Defaults[.windowSize] = previousSize }
    try SyntheticBenchmark.reportMemory("image-panel.baseline", cycle: 0)
    let probe = PanelGraphProbe()
    let panel = FloatingPanel(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), onClose: {}
    ) { PanelGraphContent(probe: probe) }
    panel.isReleasedWhenClosed = false
    defer { panel.contentView = nil; panel.close() }
    panel.contentView?.layoutSubtreeIfNeeded()
    weak let host = panel.contentView
    XCTAssertNotNil(host)
    XCTAssertNotNil(probe.resource)
    try SyntheticBenchmark.reportMemory("image-panel.loaded", cycle: 0)

    autoreleasepool { panel.close() }
    await waitForRelease { host == nil && probe.resource == nil }
    try SyntheticBenchmark.reportMemory("image-panel.closed", cycle: 0)
    XCTAssertNil(host, "A retained closed panel must not retain its SwiftUI hosting tree")
    XCTAssertNil(probe.resource, "The hosting graph must release its decoded image resources")
    XCTAssertTrue(probe.images.allSatisfy { $0.image == nil })
    XCTAssertFalse(panel.isVisible)

    withExtendedLifetime(panel) {}
  }

  func testRepeatedPanelContentRecreationReleasesImagesAndPreservesGeometry() async throws {
    let previousSize = Defaults[.windowSize]
    defer { Defaults[.windowSize] = previousSize }
    let probe = PanelGraphProbe()
    let panel = FloatingPanel(
      contentRect: NSRect(x: 120, y: 140, width: 400, height: 200), onClose: {}
    ) { PanelGraphContent(probe: probe) }
    panel.isReleasedWhenClosed = false
    defer { panel.close() }
    let frame = panel.frame

    for cycle in 1...10 {
      autoreleasepool {
        panel.prepareContent()
        // Preparing an already mounted presentation must not create another tree.
        panel.prepareContent()
        panel.contentView?.layoutSubtreeIfNeeded()
      }
      weak let host = panel.contentView
      XCTAssertNotNil(probe.resource)
      XCTAssertEqual(probe.creations, cycle)
      XCTAssertEqual(panel.frame, frame)
      try SyntheticBenchmark.reportMemory("image-panel-cycle.loaded", cycle: cycle)
      autoreleasepool { panel.close() }
      await waitForRelease { host == nil && probe.resource == nil && probe.images.allSatisfy { $0.image == nil } }
      XCTAssertNil(host)
      XCTAssertNil(probe.resource)
      XCTAssertTrue(probe.images.allSatisfy { $0.image == nil }, "Closed presentation images must not accumulate")
      XCTAssertFalse(panel.isPresented)
      XCTAssertFalse(panel.isVisible)
      XCTAssertEqual(panel.frame, frame)
      try SyntheticBenchmark.reportMemory("image-panel-cycle.closed", cycle: cycle)
    }
    // Observe the process after normal run-loop/backend cleanup as well as
    // immediately after close. Do not force allocator purges to improve RSS.
    try await Task.sleep(for: .seconds(1))
    try SyntheticBenchmark.reportMemory("image-panel-cycle.idle", cycle: 10)
  }

  func testModifierFlagEventMonitorDoesNotRetainItsOwner() async {
    weak var observer: ModifierFlags?
    autoreleasepool {
      let flags = ModifierFlags()
      observer = flags
    }
    await waitForRelease { observer == nil }
    XCTAssertNil(observer, "The NSEvent monitor must not keep each popup's state alive")
  }

  private func waitForRelease(_ released: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(2)
    while !released(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  func testMountedRowReleasesBitmapOutsideViewportAndReloadsOnReentry() async throws {
    let state = RowHostState(viewport: CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000))
    let probe = RowRenderProbe()
    let decorator = try makeDecorator(probe: probe)
    let (window, host) = makeHost(decorator: decorator, state: state)
    defer { window.contentView = nil; window.close(); decorator.cleanupImages() }

    guard await waitForLayout(host, window: window, until: { decorator.thumbnailImage != nil }) else {
      XCTFail("Hidden native host did not mount and load the visible HistoryItemView")
      return
    }
    XCTAssertEqual(state.appearances, 1)
    XCTAssertEqual(state.disappearances, 0)
    XCTAssertEqual(probe.count, 1)
    XCTAssertFalse(window.isVisible, "Lifecycle coverage must not show a window")

    state.viewport = CGRect(x: 1_000_000, y: 1_000_000, width: 400, height: 200)
    guard await waitForLayout(host, window: window, until: {
      decorator.thumbnailImage == nil && decorator.thumbnailImageGenerationTask == nil
    }) else {
      XCTFail("A retained mounted row kept its bitmap after leaving the viewport")
      return
    }
    XCTAssertEqual(state.appearances, 1)
    XCTAssertEqual(state.disappearances, 0, "The bitmap must be released without onDisappear")

    state.viewport = CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)
    guard await waitForLayout(host, window: window, until: { decorator.thumbnailImage != nil }) else {
      XCTFail("The same retained row did not reload after viewport reentry")
      return
    }
    XCTAssertEqual(probe.count, 2, "Inline data is uncached, so reentry must issue another render")
    XCTAssertEqual(state.appearances, 1)
    XCTAssertEqual(state.disappearances, 0)
    XCTAssertFalse(window.isVisible)
  }

  func testPinnedRowWithoutScrollViewportLoadsInHiddenHost() async throws {
    let state = RowHostState(viewport: nil)
    let probe = RowRenderProbe()
    let decorator = try makeDecorator(probe: probe)
    decorator.item.pin = "b"
    let (window, host) = makeHost(decorator: decorator, state: state)
    defer { window.contentView = nil; window.close(); decorator.cleanupImages() }

    guard await waitForLayout(host, window: window, until: { decorator.thumbnailImage != nil }) else {
      XCTFail("A pinned row with no scroll viewport must load after appearing")
      return
    }
    XCTAssertEqual(state.appearances, 1)
    XCTAssertEqual(probe.count, 1)
    XCTAssertFalse(window.isVisible)
  }

  private func makeDecorator(probe: RowRenderProbe) throws -> HistoryItemDecorator {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 32,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 64 * 4, bitsPerPixel: 32
    ))
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    let item = HistoryItem(contents: [HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue,
                                                        value: data)])
    let loader = ImageThumbnailLoader { _, size in
      probe.rendered()
      return NSImage(size: size)
    }
    return HistoryItemDecorator(item, imageLoader: loader)
  }

  private func makeHost(decorator: HistoryItemDecorator, state: RowHostState) -> (
    NSWindow, NSHostingView<RowHost>
  ) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: RowHost(decorator: decorator, state: state))
    host.frame = NSRect(x: 0, y: 0, width: 400, height: 100)
    window.contentView = host
    return (window, host)
  }

  // Allow SwiftUI observation, layout and the serial image worker to progress.
  // Poll a concrete condition with a short interval, never show/activate a window.
  private func waitForLayout(_ host: NSView, window: NSWindow,
                             until condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    repeat {
      host.needsLayout = true
      window.layoutIfNeeded()
      host.layoutSubtreeIfNeeded()
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    } while clock.now < deadline
    return condition()
  }
}

private struct PopupSnapshotHost: View {
  let appState: AppState
  @FocusState private var searchFocused: Bool
  @State private var modifierFlags = ModifierFlags()

  var body: some View {
    HistoryBrowserView(searchFocused: $searchFocused)
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(appState)
      .environment(modifierFlags)
      .environment(\.scenePhase, .background)
      .environment(\.locale, Locale(identifier: "en"))
  }
}

@MainActor
@Observable
private final class RowHostState {
  var viewport: CGRect?
  var appearances = 0
  var disappearances = 0

  init(viewport: CGRect?) { self.viewport = viewport }
}

private struct RowHost: View {
  let decorator: HistoryItemDecorator
  let state: RowHostState
  private let modifierFlags = ModifierFlags()

  var body: some View {
    HistoryItemView(item: decorator, index: 0)
      .frame(width: 400, height: 100)
      .environment(AppState.shared)
      .environment(modifierFlags)
      .environment(\.scenePhase, .active)
      .environment(\.historyViewport, state.viewport)
      .onAppear { state.appearances += 1 }
      .onDisappear { state.disappearances += 1 }
  }
}

private final class RowRenderProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var renders = 0
  var count: Int { lock.withLock { renders } }
  func rendered() { lock.withLock { renders += 1 } }
}

@MainActor
private final class PanelGraphProbe {
  weak var resource: PanelGraphImages?
  var images: [WeakPanelImage] = []
  var creations = 0
}

private final class WeakPanelImage {
  weak var image: NSImage?
  init(_ image: NSImage) { self.image = image }
}

private final class PanelGraphImages {
  let images: [NSImage]

  init() {
    // Real touched bitmap allocations, not an estimate based on compressed PNG
    // sizes. The factory captures only the probe, never these image resources.
    images = (0..<8).map { index in
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1_024, pixelsHigh: 1_024,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4_096, bitsPerPixel: 32
      )!
      memset(bitmap.bitmapData!, Int32(index + 1), bitmap.bytesPerRow * bitmap.pixelsHigh)
      let image = NSImage(size: NSSize(width: 128, height: 128))
      image.addRepresentation(bitmap)
      return image
    }
  }
}

private struct PanelGraphContent: View {
  @State private var resource: PanelGraphImages

  init(probe: PanelGraphProbe) {
    let resource = PanelGraphImages()
    probe.resource = resource
    probe.images.append(contentsOf: resource.images.map(WeakPanelImage.init))
    probe.creations += 1
    _resource = State(initialValue: resource)
  }

  var body: some View {
    ScrollView {
      LazyVStack {
        ForEach(resource.images.indices, id: \.self) { index in
          Image(nsImage: resource.images[index])
        }
      }
    }
  }
}
