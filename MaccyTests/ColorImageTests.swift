import QuartzCore
import XCTest
@testable import Maccy

class ColorImageTests: XCTestCase {
  func testPopupFadeIsShortAndDoesNotChangeModelOpacityOrGeometry() throws {
    let layer = CALayer()
    layer.frame = CGRect(x: 15, y: 20, width: 400, height: 600)
    let frame = layer.frame
    let transform = layer.transform
    PopupPresentationAnimation.prepare(layer, animated: true, reduceMotion: false)
    let fade = try XCTUnwrap(layer.animation(forKey: PopupPresentationAnimation.key) as? CABasicAnimation)
    XCTAssertEqual(fade.keyPath, "opacity")
    XCTAssertEqual(fade.duration, 0.08)
    XCTAssertEqual((fade.fromValue as? NSNumber)?.doubleValue, 0)
    XCTAssertEqual((fade.toValue as? NSNumber)?.doubleValue, 1)
    XCTAssertEqual(layer.opacity, 1)
    XCTAssertEqual(layer.frame, frame)
    XCTAssertTrue(CATransform3DEqualToTransform(layer.transform, transform))
  }

  func testPopupFadeRespectsReducedMotionAndClearsPreviousPresentation() {
    let layer = CALayer()
    for _ in 0..<3 {
      PopupPresentationAnimation.prepare(layer, animated: true, reduceMotion: false)
      XCTAssertEqual(layer.animationKeys(), [PopupPresentationAnimation.key])
    }
    PopupPresentationAnimation.prepare(layer, animated: true, reduceMotion: true)
    XCTAssertNil(layer.animation(forKey: PopupPresentationAnimation.key))
    XCTAssertEqual(layer.opacity, 1)
    PopupPresentationAnimation.prepare(layer, animated: false, reduceMotion: false)
    XCTAssertNil(layer.animation(forKey: PopupPresentationAnimation.key))
    PopupPresentationAnimation.prepare(layer, animated: true, reduceMotion: false)
    PopupPresentationAnimation.reset(layer)
    XCTAssertNil(layer.animation(forKey: PopupPresentationAnimation.key))
    XCTAssertEqual(layer.opacity, 1)
  }

  func testColorImageFromShortHex() {
    XCTAssertNotNil(ColorImage.from("fff"))
  }

  func testColorFromFullHex() {
    XCTAssertNotNil(ColorImage.from("#ff8942"))
  }

  func testColorFromNotHex() {
    XCTAssertNil(ColorImage.from("foo"))
  }

  func testCustomPaletteColorsCanBeReorderedMovedAndRemoved() throws {
    let suite = "ColorPaletteStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ColorPaletteStore(defaults: defaults)
    let first = try XCTUnwrap(store.createPalette(name: "First"))
    let second = try XCTUnwrap(store.createPalette(name: "Second"))
    let red = ColorValue(red: 1, green: 0, blue: 0)
    let green = ColorValue(red: 0, green: 1, blue: 0)
    let blue = ColorValue(red: 0, green: 0, blue: 1)
    store.addColor(red, to: first.id)
    store.addColor(green, to: first.id)
    store.addColor(blue, to: first.id)

    var firstColors = try XCTUnwrap(store.customPalettes.first { $0.id == first.id }).colors
    store.moveColor(id: firstColors[0].id, in: first.id, before: firstColors[2].id)
    firstColors = try XCTUnwrap(store.customPalettes.first { $0.id == first.id }).colors
    XCTAssertEqual(firstColors.map(\.value), [green, blue, red])

    store.moveColor(id: firstColors[0].id, from: first.id, to: second.id)
    XCTAssertEqual(try XCTUnwrap(store.customPalettes.first { $0.id == second.id }).colors.map(\.value), [green])

    firstColors = try XCTUnwrap(store.customPalettes.first { $0.id == first.id }).colors
    store.removeColor(id: firstColors[0].id, from: first.id)
    XCTAssertEqual(try XCTUnwrap(store.customPalettes.first { $0.id == first.id }).colors.map(\.value), [red])
    XCTAssertEqual(ColorPaletteStore(defaults: defaults).customPalettes, store.customPalettes)
  }
}
