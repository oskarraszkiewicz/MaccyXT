import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Maccy

final class IntegrationThemeTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var integrationDirectory: URL { temporaryDirectory.appendingPathComponent("MaccyXT/Integrations") }

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: temporaryDirectory)
    }

    func testThemeIsOptInAndOnlyMaccyXTOverlayIsRead() throws {
        try createDirectories()
        try write("themes/graphite.json", ##"{"version":1,"otherProfile":{"row":{"fontSize":99}},"maccyXT":{"row":{"fontSize":14,"text":"#12aBef"}}}"##)
        XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        let theme = try XCTUnwrap(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        XCTAssertEqual(theme.row?.fontSize, 14)
        XCTAssertEqual(theme.row?.text?.red, 18.0 / 255)
        XCTAssertEqual(theme.row?.text?.green, 171.0 / 255)
        XCTAssertEqual(theme.row?.text?.blue, 239.0 / 255)
        XCTAssertNil(theme.panel)
        XCTAssertNil(theme.search)
    }

    @MainActor
    func testLiveRefreshRecoversFromMissingThemeAndClearsWhenOptInIsRemoved() async throws {
        try createDirectories()
        let root = try XCTUnwrap(temporaryDirectory)
        let config = "config.json"
        let file = "themes/graphite.json"
        let selector = #"{"version":1,"theme":"graphite"}"#
        try write(config, selector)
        let missing = IntegrationTheme.readSelection(applicationSupportDirectory: root)
        XCTAssertTrue(missing.isOptedIn)
        XCTAssertNil(missing.theme)

        let appearance = IntegrationAppearance()
        let applied = expectation(description: "published theme applied")
        let replaced = expectation(description: "atomic replacement applied")
        let cleared = expectation(description: "opt-out restores native appearance")
        appearance.startRefreshing(interval: .milliseconds(15), read: {
            IntegrationTheme.readSelection(applicationSupportDirectory: root)
        }) {
            switch appearance.theme?.palette?.accent?.red {
            case 0: applied.fulfill()
            case 1: replaced.fulfill()
            case nil: cleared.fulfill()
            default: XCTFail("Unexpected theme")
            }
        }
        defer { appearance.stopRefreshing() }
        // A separate publisher can write the shared palette without the editor
        // or any app-specific protocol. MaccyXT never writes the selection back.
        try write(file, ##"{"version":1,"maccyXT":{"palette":{"background":"#123456","opacity":0.5,"accent":"#00FFFF"},"row":{"fontSize":14}},"anotherReader":{"key":"value"}}"##)
        await fulfillment(of: [applied], timeout: 3)
        let replacement = ##"{"version":1,"maccyXT":{"palette":{"background":"#123456","opacity":0.5,"accent":"#FF00FF"},"row":{"fontSize":14}},"anotherReader":{"key":"value"}}"##
        try write(file, replacement)
        await fulfillment(of: [replaced], timeout: 3)
        XCTAssertEqual(appearance.theme?.panelOpacity, 0.5)
        XCTAssertEqual(appearance.theme?.resolvedPicker?.accent?.red, 1)
        XCTAssertEqual(appearance.theme?.row?.fontSize, 14)
        XCTAssertEqual(try Data(contentsOf: integrationDirectory.appendingPathComponent(config)), Data(selector.utf8))
        XCTAssertEqual(try Data(contentsOf: integrationDirectory.appendingPathComponent(file)), Data(replacement.utf8))
        try write(config, #"{"version":1}"#)
        await fulfillment(of: [cleared], timeout: 3)
        XCTAssertFalse(IntegrationTheme.readSelection(applicationSupportDirectory: root).isOptedIn)
        XCTAssertNil(appearance.theme)
    }

    func testValidPartialPanelSearchAndRowValues() throws {
        try createDirectories()
        try write("config.json", #"{"version":1,"theme":"1-dark"}"#)
        try write("themes/1-dark.json", ##"{"version":1,"maccyXT":{"panel":{"background":"#000000","gradientEnd":"#FFFFFF","cornerRadius":8},"search":{"fontSize":26},"row":{"minHeight":64,"cornerRadius":2}}}"##)
        let value = try XCTUnwrap(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        XCTAssertEqual(value.panel?.cornerRadius, 8)
        XCTAssertEqual(value.panel?.background?.red, 0)
        XCTAssertEqual(value.panel?.gradientEnd?.green, 1)
        XCTAssertEqual(value.search?.fontSize, 26)
        XCTAssertEqual(value.row?.minHeight, 64)
        XCTAssertEqual(value.row?.cornerRadius, 2)
        XCTAssertNil(value.row?.text)
    }

    func testMenuBarStudioVersionOneExport() throws {
        try createDirectories()
        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        // Same full wire fixture as MenuBar Studio's publisher check.
        try write("themes/graphite.json", ##"""
        {"version":1,"maccyXT":{"panel":{"background":"#112233","gradientEnd":"#445566","border":"#ABCDEF","cornerRadius":16},"search":{"background":"#112233","text":"#FFFFFF","fontSize":16},"row":{"text":"#EEEEEE","selection":"#225588","selectedText":"#FFFFFF","fontSize":13,"minHeight":30,"cornerRadius":8}}}
        """##)
        let theme = try XCTUnwrap(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        XCTAssertEqual(theme.panel?.cornerRadius, 16)
        XCTAssertEqual(theme.panel?.gradientEnd?.blue, 102.0 / 255)
        XCTAssertEqual(theme.panel?.border?.red, 171.0 / 255)
        XCTAssertEqual(theme.search?.background?.green, 34.0 / 255)
        XCTAssertEqual(theme.search?.text?.blue, 1)
        XCTAssertEqual(theme.search?.fontSize, 16)
        XCTAssertEqual(theme.row?.text?.red, 238.0 / 255)
        XCTAssertEqual(theme.row?.selection?.green, 85.0 / 255)
        XCTAssertEqual(theme.row?.selectedText?.blue, 1)
        XCTAssertEqual(theme.row?.fontSize, 13)
        XCTAssertEqual(theme.row?.minHeight, 30)
        XCTAssertEqual(theme.row?.cornerRadius, 8)
    }

    func testExpandedStudioThemeReadsPaletteEffectsAndAdditionalSurfaces() throws {
        try createDirectories()
        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        try write("themes/graphite.json", ##"""
        {"version":1,"maccyXT":{
          "palette":{"background":"#112233","gradientEnd":"#445566","opacity":0.6},
          "panel":{"opacity":0.7,"blur":12,"saturation":1.5,"brightness":0.2,"contrast":1.3,
            "pattern":{"kind":"dots","first":"#112233","second":"#445566","cellSize":24,"density":0.5,"angle":45}},
          "picker":{"background":"#223344","selection":"#445566","accent":"#FFEEDD","cornerRadius":10},
          "preview":{"background":"#223344","text":"#FFFFFF"},
          "stack":{"background":"#223344","text":"#EEEEEE","selection":"#445566"}
        }}
        """##)
        let theme = try XCTUnwrap(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        XCTAssertEqual(theme.panelBackground, theme.palette?.background)
        XCTAssertEqual(theme.panelGradientEnd, theme.palette?.gradientEnd)
        XCTAssertEqual(theme.panelOpacity, 0.7)
        XCTAssertEqual(theme.panel?.blur, 12)
        XCTAssertEqual(theme.panel?.pattern?.kind, .dots)
        XCTAssertEqual(theme.panel?.pattern?.angle, 45)
        XCTAssertEqual(theme.picker?.cornerRadius, 10)
        XCTAssertNotNil(theme.picker?.accent)
        XCTAssertNotNil(theme.preview?.text)
        XCTAssertNotNil(theme.stack?.selection)

        try write("themes/graphite.json", ##"""
        {"version":1,"maccyXT":{"palette":{"background":"#112233","gradientEnd":"#445566","opacity":0.6},
                               "panel":{"background":"#991122"}}}
        """##)
        let override = try XCTUnwrap(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        XCTAssertEqual(override.panelBackground, override.panel?.background)
        XCTAssertNil(override.panelGradientEnd)
        XCTAssertEqual(override.panelOpacity, 0.6)
    }

    func testSemanticPaletteInheritancePreservesNativeDefaultsAndExplicitOverrides() throws {
        let decoder = JSONDecoder()
        let native = try decoder.decode(IntegrationTheme.self, from: Data(##"""
        {"palette":{"background":"#123456","text":null}}
        """##.utf8))
        XCTAssertNil(native.panelBorder)
        XCTAssertNil(native.searchText)
        XCTAssertNil(native.rowText(selected: true))
        XCTAssertNil(native.rowSelection)
        XCTAssertNil(native.previewText)
        XCTAssertNil(native.resolvedPicker)
        XCTAssertNil(native.stackSelection)

        let shared = try decoder.decode(IntegrationTheme.self, from: Data(##"""
        {"palette":{"text":"#010203","secondaryText":"#112233","accent":"#223344","selection":"#334455","border":"#445566"}}
        """##.utf8))
        XCTAssertEqual(shared.palette?.secondaryText?.red, 17.0 / 255)
        XCTAssertEqual(shared.panelBorder, shared.palette?.border)
        XCTAssertEqual(shared.searchText, shared.palette?.text)
        XCTAssertEqual(shared.rowText(selected: false), shared.palette?.text)
        XCTAssertEqual(shared.rowText(selected: true), shared.palette?.text)
        XCTAssertEqual(shared.previewText, shared.palette?.text)
        XCTAssertEqual(shared.rowSelection, shared.palette?.selection)
        XCTAssertEqual(shared.stackSelection, shared.palette?.selection)
        XCTAssertEqual(shared.resolvedPicker?.selection, shared.palette?.selection)
        XCTAssertEqual(shared.resolvedPicker?.accent, shared.palette?.accent)
        XCTAssertNil(shared.resolvedPicker?.background)

        let local = try decoder.decode(IntegrationTheme.self, from: Data(##"""
        {"palette":{"text":"#010203","accent":"#223344","selection":"#334455","border":"#445566"},
         "panel":{"border":"#FF0000"},"search":{"text":"#FFFFFF"},
         "row":{"text":"#778899","selectedText":"#FFEEFF","selection":"#8899AA"},
         "preview":{"text":"#AAFFEE"},"stack":{"selection":"#229966"},
         "picker":{"accent":"#334499","background":"#112255","cornerRadius":12}}
        """##.utf8))
        XCTAssertEqual(local.panelBorder, local.panel?.border)
        XCTAssertEqual(local.searchText, local.search?.text)
        XCTAssertEqual(local.rowText(selected: false), local.row?.text)
        XCTAssertEqual(local.rowText(selected: true), local.row?.selectedText)
        XCTAssertEqual(local.rowSelection, local.row?.selection)
        XCTAssertEqual(local.previewText, local.preview?.text)
        XCTAssertEqual(local.stackSelection, local.stack?.selection)
        XCTAssertEqual(local.resolvedPicker?.selection, local.palette?.selection)
        XCTAssertEqual(local.resolvedPicker?.accent, local.picker?.accent)
        XCTAssertEqual(local.resolvedPicker?.background, local.picker?.background)
        XCTAssertEqual(local.resolvedPicker?.cornerRadius, 12)
    }

    func testMalformedSemanticPaletteColorsRejectTheme() throws {
        try createDirectories()
        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        for role in ["text", "secondaryText", "accent", "selection", "border"] {
            try write("themes/graphite.json", ##"{"version":1,"maccyXT":{"palette":{"\##(role)":"#1234ZZ"}}}"##)
            XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory), role)
        }
    }

    func testTypographyAndSpacingAreOptionalAndBounded() throws {
        let decoder = JSONDecoder()
        func style(_ json: String) throws -> IntegrationTheme {
            try decoder.decode(IntegrationTheme.self, from: Data(json.utf8))
        }
        let native = try style(#"{"panel":{},"search":{},"row":{},"preview":{}}"#)
        XCTAssertNil(native.panel?.horizontalPadding)
        XCTAssertNil(native.panel?.sectionSpacing)
        XCTAssertNil(native.search?.fontWeight)
        XCTAssertNil(native.search?.fontDesign)
        XCTAssertNil(native.search?.cornerRadius)
        XCTAssertNil(native.row?.horizontalPadding)
        XCTAssertNil(native.row?.verticalPadding)
        XCTAssertNil(native.preview?.fontSize)
        let custom = try style(#"""
        {"panel":{"horizontalPadding":0,"sectionSpacing":18},
         "search":{"fontWeight":"medium","fontDesign":"rounded","cornerRadius":24},
         "row":{"fontWeight":"bold","fontDesign":"default","horizontalPadding":24,"verticalPadding":12},
         "preview":{"fontSize":28,"fontWeight":"semibold","fontDesign":"serif"}}
        """#)
        XCTAssertEqual(custom.panel?.horizontalPadding, 0)
        XCTAssertEqual(custom.panel?.sectionSpacing, 18)
        XCTAssertEqual(custom.search?.fontWeight, .medium)
        XCTAssertEqual(custom.search?.fontDesign, .rounded)
        XCTAssertEqual(custom.search?.cornerRadius, 24)
        XCTAssertEqual(custom.row?.fontWeight, .bold)
        XCTAssertEqual(custom.row?.fontDesign, .default)
        XCTAssertEqual(custom.row?.horizontalPadding, 24)
        XCTAssertEqual(custom.row?.verticalPadding, 12)
        XCTAssertEqual(custom.preview?.fontSize, 28)
        XCTAssertEqual(custom.preview?.fontWeight, .semibold)
        XCTAssertEqual(custom.preview?.fontDesign, .serif)
        for invalid in [
            #"{"panel":{"horizontalPadding":-1}}"#, #"{"panel":{"sectionSpacing":19}}"#,
            #"{"search":{"cornerRadius":25}}"#, #"{"search":{"fontWeight":"heavy"}}"#,
            #"{"row":{"horizontalPadding":25}}"#, #"{"row":{"verticalPadding":13}}"#,
            #"{"row":{"fontDesign":"Custom Font"}}"#, #"{"preview":{"fontSize":29}}"#
        ] {
            XCTAssertThrowsError(try style(invalid), invalid)
        }
    }

    func testArtworkDecodesBoundedJPEGAndRejectsOtherInput() throws {
        try createDirectories()
        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        let bytes = try jpeg(width: 32).base64EncodedString()
        try write("themes/graphite.json", #"{"version":1,"maccyXT":{"panel":{"image":{"jpeg":"\#(bytes)","layout":"tile","tileSize":24}}}}"#)
        let artwork = try XCTUnwrap(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory)?.panel?.image)
        XCTAssertEqual(artwork.layout, .tile)
        XCTAssertEqual(artwork.makeImage()?.width, 32)
        for invalid in ["YQ==", try jpeg(width: 1025).base64EncodedString(),
                        Data(repeating: 1, count: 40 * 1024 + 1).base64EncodedString()] {
            try write("themes/graphite.json", #"{"version":1,"maccyXT":{"panel":{"image":{"jpeg":"\#(invalid)","layout":"fill","tileSize":24}}}}"#)
            XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        }
    }

    private func jpeg(width: Int) throws -> Data {
        try imageData(width: width, type: .jpeg)
    }

    private func imageData(width: Int, type: UTType) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 16, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0, green: 0.5, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 16))
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @MainActor
    func testIconOnlyThemeAndBundleFallbackOrder() throws {
        try createDirectories()
        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        try write("themes/graphite.json", ##"""
        {"version":1,"maccyXT":{"icons":{"application":{"size":23,"tint":"#345678","monochrome":false,
        "icon":{"symbol":"star.fill"},"overrides":{"com.apple.Safari":{"asset":"safari"}}},
        "statusItem":{"size":18,"icon":{"symbol":"paperclip","template":false}}}}}
        """##)
        let icons = try XCTUnwrap(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory)?.icons)
        let app = try XCTUnwrap(icons.application)
        XCTAssertEqual(app.size, 23)
        XCTAssertEqual(app.tint?.red, 52.0 / 255)
        XCTAssertEqual(app.monochrome, false)
        XCTAssertEqual(app.references(for: "com.apple.Safari").map(\.asset), ["safari", nil])
        XCTAssertEqual(app.references(for: "com.apple.Finder").map(\.symbol), ["star.fill"])
        let fallback = try XCTUnwrap(IntegrationIconPresentation.replacement(for: app, bundleIdentifier: "com.apple.Safari",
                                                                             size: 23, pixels: [:]))
        XCTAssertTrue(IntegrationIconPresentation.usesTemplate(fallback, style: app))
        let status = try XCTUnwrap(icons.statusItem)
        XCTAssertFalse(try XCTUnwrap(status.icon).isTemplate)
        XCTAssertEqual(icons.assetIDs, ["safari"])
    }

    func testInvalidIconThemeFieldsRejectSnapshot() throws {
        try createDirectories()
        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        for icons in [
            #"{"application":{"size":33}}"#,
            #"{"application":{"monochrome":7}}"#,
            ##"{"application":{"tint":"#123"}} "##,
            #"{"application":{"icon":{"symbol":"star.fill","asset":"star"}}}"#,
            #"{"application":{"overrides":{"com..test":{"symbol":"star.fill"}}}}"#,
            #"{"statusItem":{"overrides":{"com.apple.Finder":{"symbol":"star.fill"}}}}"#
        ] {
            try write("themes/graphite.json", #"{"version":1,"maccyXT":{"icons":\#(icons)}}"#)
            XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory), icons)
        }
    }

    func testIconAssetOnlyServesCurrentRegularPNG() throws {
        try createDirectories()
        let canonical = try XCTUnwrap(realpath(temporaryDirectory.path, nil))
        defer { free(canonical) }
        let parent = URL(fileURLWithPath: String(cString: canonical))
        let icons = integrationDirectory.appendingPathComponent("icons", isDirectory: true)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        let file = icons.appendingPathComponent("clipboard.png")
        func read() -> CGImage? {
            IntegrationIconReader.pixels(for: "clipboard", applicationDirectoryName: "MaccyXT", applicationSupport: parent)
        }
        try imageData(width: 16, type: .png).write(to: file, options: .atomic)
        XCTAssertEqual(read()?.width, 16)
        try imageData(width: 24, type: .png).write(to: file, options: .atomic)
        XCTAssertEqual(read()?.width, 24)
        let outside = temporaryDirectory.appendingPathComponent("outside.png")
        try FileManager.default.moveItem(at: file, to: outside)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertNil(read())
        try FileManager.default.removeItem(at: file)
        try FileManager.default.linkItem(at: outside, to: file)
        XCTAssertNil(read())
        try FileManager.default.removeItem(at: file)
        try imageData(width: 513, type: .png).write(to: file, options: .atomic)
        XCTAssertNil(read())
    }

    func testUnsupportedVersionsAndInvalidFieldsRejectWholeTheme() throws {
        try createDirectories()
        try write("config.json", #"{"version":2,"theme":"graphite"}"#)
        try write("themes/graphite.json", #"{"version":1,"maccyXT":{"row":{"fontSize":14}}}"#)
        XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        for invalid in [
            #"{"version":2,"maccyXT":{"row":{"fontSize":14}}}"#,
            ##"{"version":1,"maccyXT":{"panel":{"gradientEnd":"#ffffff"}}}"##,
            #"{"version":1,"maccyXT":{"row":{"fontSize":24.1}}}"#,
            ##"{"version":1,"maccyXT":{"search":{"background":"#12345g"}}}"##,
            #"{"version":1,"maccyXT":{"panel":{"opacity":1.01}}}"#,
            #"{"version":1,"maccyXT":{"panel":{"blur":25}}}"#,
            ##"{"version":1,"maccyXT":{"panel":{"pattern":{"kind":"dots","first":"#112233","second":"#445566","cellSize":4,"density":0.5,"angle":45}}}}"##,
            #"{"version":1,"maccyXT":{"picker":{"cornerRadius":21}}}"#
        ] {
            try write("themes/graphite.json", invalid)
            XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory), "Expected rejection for \(invalid)")
        }
    }

    func testThemeIDsRejectPathsAndUnsupportedCharacters() throws {
        try createDirectories()
        for id in ["../graphite", "/tmp/theme", "Graphite", "two words", "é", "a\\b"] {
            try write("config.json", #"{"version":1,"theme":"\#(id)"}"#)
            XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        }
        try write("config.json", #"{"version":1,"theme":"a"}"#)
        try write("themes/a.json", #"{"version":1,"maccyXT":{"row":{"fontSize":12}}}"#)
        XCTAssertNotNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
    }

    func testSymlinkedConfigThemeAndDirectoryAreRejected() throws {
        try createDirectories()
        let outside = temporaryDirectory.appendingPathComponent("outside.json")
        try Data(#"{"version":1,"theme":"graphite"}"#.utf8).write(to: outside)
        XCTAssertEqual(symlink(outside.path, integrationDirectory.appendingPathComponent("config.json").path), 0)
        XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))

        try FileManager.default.removeItem(at: integrationDirectory.appendingPathComponent("config.json"))
        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        let themes = integrationDirectory.appendingPathComponent("themes")
        let themeFile = themes.appendingPathComponent("graphite.json")
        try Data(#"{"version":1,"maccyXT":{"row":{"fontSize":12}}}"#.utf8).write(to: outside)
        XCTAssertEqual(symlink(outside.path, themeFile.path), 0)
        XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        try FileManager.default.removeItem(at: themes)
        try FileManager.default.moveItem(at: outside, to: temporaryDirectory.appendingPathComponent("graphite.json"))
        XCTAssertEqual(symlink(temporaryDirectory.path, themes.path), 0)
        XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
    }

    func testSpecialFilesAndOversizedFilesAreRejected() throws {
        try createDirectories()
        let configPath = integrationDirectory.appendingPathComponent("config.json").path
        XCTAssertEqual(mkfifo(configPath, 0o600), 0)
        XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))

        try FileManager.default.removeItem(atPath: configPath)
        try Data(repeating: 65, count: 4 * 1024 + 1).write(to: URL(fileURLWithPath: configPath))
        XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))

        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        try Data(repeating: 65, count: 64 * 1024 + 1).write(to: integrationDirectory.appendingPathComponent("themes/graphite.json"))
        XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
    }

    func testThemeAndActionsHaveSeparateExplicitOptIns() throws {
        try createDirectories()
        try write("config.json", #"{"version":1,"actions":["open-history","reload-theme"]}"#)
        XCTAssertNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        XCTAssertEqual(IntegrationTheme.enabledActions(applicationSupportDirectory: temporaryDirectory), ["open-history", "reload-theme"])

        try write("config.json", #"{"version":1,"theme":"graphite"}"#)
        XCTAssertEqual(IntegrationTheme.enabledActions(applicationSupportDirectory: temporaryDirectory), [])
        try write("themes/graphite.json", #"{"version":1,"maccyXT":{"row":{"fontSize":12}}}"#)
        XCTAssertNotNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        XCTAssertEqual(IntegrationTheme.enabledActions(applicationSupportDirectory: temporaryDirectory), [])
    }

    func testUnknownActionDeniesAllActionsAndMissingActionsDefaultEmpty() throws {
        try createDirectories()
        try write("config.json", #"{"version":1,"theme":"graphite","actions":["open-history","future-action"]}"#)
        try write("themes/graphite.json", #"{"version":1,"maccyXT":{"row":{"fontSize":12}}}"#)
        XCTAssertEqual(IntegrationTheme.enabledActions(applicationSupportDirectory: temporaryDirectory), [])
        XCTAssertNotNil(IntegrationTheme.load(applicationSupportDirectory: temporaryDirectory))
        try write("config.json", #"{"version":1}"#)
        XCTAssertEqual(IntegrationTheme.enabledActions(applicationSupportDirectory: temporaryDirectory), [])
        let actions = (0..<9).map { _ in "\"open-history\"" }.joined(separator: ",")
        try write("config.json", "{\"version\":1,\"actions\":[\(actions)]}")
        XCTAssertEqual(IntegrationTheme.enabledActions(applicationSupportDirectory: temporaryDirectory), [])
    }

    private func createDirectories() throws {
        try FileManager.default.createDirectory(at: integrationDirectory.appendingPathComponent("themes"), withIntermediateDirectories: true)
    }

    private func write(_ relativePath: String, _ contents: String) throws {
        let url = integrationDirectory.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url, options: .atomic)
    }
}
