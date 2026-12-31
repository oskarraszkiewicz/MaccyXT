import AppKit
import Defaults
import Foundation

enum PopupPosition: String, CaseIterable, Identifiable, CustomStringConvertible, Defaults.Serializable {
  case cursor
  case statusItem
  case window
  case center
  case lastPosition

  var id: Self { self }

  var description: String {
    switch self {
    case .cursor:
      return NSLocalizedString("PopupAtCursor", tableName: "AppearanceSettings", comment: "")
    case .statusItem:
      return NSLocalizedString("PopupAtMenuBarIcon", tableName: "AppearanceSettings", comment: "")
    case .window:
      return NSLocalizedString("PopupAtWindowCenter", tableName: "AppearanceSettings", comment: "")
    case .center:
      return NSLocalizedString("PopupAtScreenCenter", tableName: "AppearanceSettings", comment: "")
    case .lastPosition:
      return NSLocalizedString("PopupAtLastPosition", tableName: "AppearanceSettings", comment: "")
    }
  }

  func frame(size: NSSize, statusBarButton: NSStatusBarButton?) -> NSRect {
    switch self {
    case .center:
      if let visible = NSScreen.forPopup?.visibleFrame {
        return Self.fitted(size, in: visible) { NSRect.centered(ofSize: $0, in: visible).origin }
      }
    case .window:
      if let target = NSWorkspace.shared.frontmostApplication?.windowFrame {
        let visible = Self.screen(overlapping: target)?.visibleFrame ?? Self.spotlightScreen?.visibleFrame
        return Self.fitted(size, in: visible) { NSRect.centered(ofSize: $0, in: target).origin }
      }
    case .statusItem:
      if let statusBarButton {
        let rectInWindow = statusBarButton.convert(statusBarButton.bounds, to: nil)
        if let screenRect = statusBarButton.window?.convertToScreen(rectInWindow) {
          let visible = (statusBarButton.window?.screen ?? Self.spotlightScreen)?.visibleFrame
          return Self.fitted(size, in: visible) {
            NSPoint(x: screenRect.minX, y: screenRect.minY - $0.height)
          }
        }
      }
    case .lastPosition:
      if let visible = NSScreen.forPopup?.visibleFrame {
        let relativePos = Defaults[.windowPosition]
        let anchorX = visible.minX + visible.width * relativePos.x
        let anchorY = visible.minY + visible.height * relativePos.y
        // Anchor is top middle of frame
        return Self.fitted(size, in: visible) {
          NSPoint(x: anchorX - $0.width / 2, y: anchorY - $0.height)
        }
      }
    default:
      break
    }

    let mouseLocation = NSEvent.mouseLocation
    return Self.fitted(size, in: Self.spotlightScreen?.visibleFrame) {
      NSPoint(x: mouseLocation.x, y: mouseLocation.y - $0.height)
    }
  }

  static func quickSearchFrame() -> NSRect {
    let savedSize = Defaults[.quickSearchWindowSize]
    let size = NSSize(width: max(savedSize.width, 320), height: max(savedSize.height, 180))
    guard Defaults[.quickSearchWindowPositionSet] else {
      return spotlightFrame(size: size)
    }

    let savedOrigin = Defaults[.quickSearchWindowPosition]
    let savedFrame = NSRect(origin: savedOrigin, size: size)
    let targetScreen = screen(overlapping: savedFrame) ?? spotlightScreen
    return fitted(size, in: targetScreen?.visibleFrame) { _ in savedOrigin }
  }

  static func spotlightFrame(size: NSSize) -> NSRect {
    let visible = spotlightScreen?.visibleFrame
    return fitted(size, in: visible) { fittedSize in
      guard let visible else { return .zero }
      return NSPoint(
        x: visible.midX - fittedSize.width / 2,
        y: visible.maxY - fittedSize.height - min(140, visible.height * 0.14)
      )
    }
  }

  static func spotlightSize() -> NSSize {
    guard let frame = spotlightScreen?.visibleFrame else {
      return NSSize(width: 480, height: 720)
    }

    return NSSize(
      width: min(max(1, frame.width - 32), 480),
      height: min(max(1, frame.height - 32), 720)
    )
  }

  static func colorPickerSize() -> NSSize {
    let size = spotlightSize()
    return NSSize(width: min(size.width, 480), height: min(size.height, 720))
  }

  private static var spotlightScreen: NSScreen? {
    let mouseLocation = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
      ?? NSApp.keyWindow?.screen
      ?? NSScreen.main
  }

  private static func screen(overlapping rect: NSRect) -> NSScreen? {
    let candidates = NSScreen.screens
    return overlappingScreenIndex(for: rect, visibleFrames: candidates.map(\.visibleFrame)).map { candidates[$0] }
  }

  static func overlappingScreenIndex(for rect: NSRect, visibleFrames: [NSRect]) -> Int? {
    func area(_ index: Int) -> CGFloat {
      let overlap = visibleFrames[index].intersection(rect)
      return overlap.isNull ? 0 : overlap.width * overlap.height
    }
    return visibleFrames.indices.filter { area($0) > 0 }.max { area($0) < area($1) }
  }

  /// Fit on a single screen, then compute the anchor using the fitted size.
  static func fitted(_ size: NSSize, in visible: NSRect?, anchoredAt anchor: (NSSize) -> NSPoint) -> NSRect {
    guard let visible else {
      return NSRect(origin: anchor(size), size: size)
    }
    let fittedSize = NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
    let origin = anchor(fittedSize)
    return NSRect(
      x: min(max(origin.x, visible.minX), visible.maxX - fittedSize.width),
      y: min(max(origin.y, visible.minY), visible.maxY - fittedSize.height),
      width: fittedSize.width,
      height: fittedSize.height
    )
  }
}
