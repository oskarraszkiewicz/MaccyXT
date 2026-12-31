import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum IntegrationAction: String, CaseIterable, Sendable {
    case openHistory = "open-history"
    case openQuickSearch = "open-quick-search"
    case openCharacterPicker = "open-character-picker"
    case reloadTheme = "reload-theme"
}

/// An explicitly opted-in, data-only theme supplied by a local integration.
/// No theme file is interpreted as executable content or as a resource path.
struct IntegrationTheme: Decodable, Sendable, Equatable {
    struct RGB: Decodable, Sendable, Equatable {
        let red: Double
        let green: Double
        let blue: Double

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let rgb: UInt32
            do {
                rgb = try IntegrationValues.rgb(value)
            } catch .invalidFormat {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected #RRGGBB")
            } catch .invalidDigit {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected ASCII hex color")
            }
            red = Double(rgb >> 16) / 255
            green = Double((rgb >> 8) & 0xFF) / 255
            blue = Double(rgb & 0xFF) / 255
        }
    }

    struct Panel: Decodable, Sendable, Equatable {
        let background: RGB?
        let gradientEnd: RGB?
        let border: RGB?
        let cornerRadius: Double?
        let horizontalPadding: Double?
        let sectionSpacing: Double?
        let opacity: Double?
        let blur: Double?
        let saturation: Double?
        let brightness: Double?
        let contrast: Double?
        let pattern: Pattern?
        let image: Artwork?

        private enum CodingKeys: String, CodingKey {
            case background, gradientEnd, border, cornerRadius, opacity, blur, saturation, brightness, contrast
            case pattern, image
            case horizontalPadding, sectionSpacing
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            background = try c.decodeIfPresent(RGB.self, forKey: .background)
            gradientEnd = try c.decodeIfPresent(RGB.self, forKey: .gradientEnd)
            border = try c.decodeIfPresent(RGB.self, forKey: .border)
            cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius)
            horizontalPadding = try c.bounded(.horizontalPadding, 0...24)
            sectionSpacing = try c.bounded(.sectionSpacing, 0...18)
            opacity = try c.bounded(.opacity, 0...1)
            blur = try c.bounded(.blur, 0...24)
            saturation = try c.bounded(.saturation, 0...2)
            brightness = try c.bounded(.brightness, -0.5...0.5)
            contrast = try c.bounded(.contrast, 0.5...2)
            pattern = try c.decodeIfPresent(Pattern.self, forKey: .pattern)
            image = try c.decodeIfPresent(Artwork.self, forKey: .image)
            guard (pattern == nil || image == nil),
                  cornerRadius.map({ (8...32).contains($0) }) ?? true else {
                throw DecodingError.dataCorruptedError(forKey: .cornerRadius, in: c, debugDescription: "Invalid panel theme")
            }
        }
    }

    struct Palette: Decodable, Sendable, Equatable {
        let background: RGB?
        let gradientEnd: RGB?
        let opacity: Double?
        let text: RGB?
        let secondaryText: RGB?
        let accent: RGB?
        let selection: RGB?
        let border: RGB?

        private enum CodingKeys: String, CodingKey {
            case background, gradientEnd, opacity, text, secondaryText, accent, selection, border
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            background = try c.decodeIfPresent(RGB.self, forKey: .background)
            gradientEnd = try c.decodeIfPresent(RGB.self, forKey: .gradientEnd)
            opacity = try c.bounded(.opacity, 0...1)
            text = try c.decodeIfPresent(RGB.self, forKey: .text)
            secondaryText = try c.decodeIfPresent(RGB.self, forKey: .secondaryText)
            accent = try c.decodeIfPresent(RGB.self, forKey: .accent)
            selection = try c.decodeIfPresent(RGB.self, forKey: .selection)
            border = try c.decodeIfPresent(RGB.self, forKey: .border)
            if gradientEnd != nil && background == nil {
                throw DecodingError.dataCorruptedError(forKey: .gradientEnd, in: c, debugDescription: "Missing palette background")
            }
        }
    }

    struct Pattern: Decodable, Sendable, Equatable {
        enum Kind: String, Decodable, Sendable { case stripes, checker, dots }
        let kind: Kind
        let first: RGB
        let second: RGB
        let cellSize: Double
        let density: Double
        let angle: Double

        private enum CodingKeys: String, CodingKey { case kind, first, second, cellSize, density, angle }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(Kind.self, forKey: .kind)
            first = try c.decode(RGB.self, forKey: .first)
            second = try c.decode(RGB.self, forKey: .second)
            cellSize = try c.boundedRequired(.cellSize, 8...120)
            density = try c.boundedRequired(.density, 0.1...0.9)
            angle = try c.boundedRequired(.angle, 0...360)
        }
    }

    struct Artwork: Decodable, Sendable, Equatable {
        enum Layout: String, Decodable, Sendable { case fill, fit, stretch, tile }
        let jpeg: Data
        let layout: Layout
        let tileSize: Double

        private enum CodingKeys: String, CodingKey { case jpeg, layout, tileSize }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let data = try c.decode(Data.self, forKey: .jpeg)
            guard data.count <= 40 * 1024, data.starts(with: [0xff, 0xd8]),
                  data.suffix(2).elementsEqual([0xff, 0xd9]),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...1024).contains(width),
                  let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...1024).contains(height) else {
                throw DecodingError.dataCorruptedError(forKey: .jpeg, in: c, debugDescription: "Invalid or oversized JPEG")
            }
            jpeg = data
            layout = try c.decode(Layout.self, forKey: .layout)
            tileSize = try c.boundedRequired(.tileSize, 12...120)
        }

        func makeImage() -> CGImage? {
            guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
    }

    enum FontWeight: String, Decodable, Sendable { case regular, medium, semibold, bold }
    enum FontDesign: String, Decodable, Sendable { case `default`, rounded, serif, monospaced }

    struct Search: Decodable, Sendable, Equatable {
        let background: RGB?
        let text: RGB?
        let fontSize: Double?
        let fontWeight: FontWeight?
        let fontDesign: FontDesign?
        let cornerRadius: Double?
        private enum CodingKeys: String, CodingKey { case background, text, fontSize, fontWeight, fontDesign, cornerRadius }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            background = try c.decodeIfPresent(RGB.self, forKey: .background)
            text = try c.decodeIfPresent(RGB.self, forKey: .text)
            fontSize = try c.bounded(.fontSize, 12...26)
            fontWeight = try c.decodeIfPresent(FontWeight.self, forKey: .fontWeight)
            fontDesign = try c.decodeIfPresent(FontDesign.self, forKey: .fontDesign)
            cornerRadius = try c.bounded(.cornerRadius, 2...24)
        }
    }

    struct Row: Decodable, Sendable, Equatable {
        let text: RGB?
        let selection: RGB?
        let selectedText: RGB?
        let fontSize: Double?
        let fontWeight: FontWeight?
        let fontDesign: FontDesign?
        let horizontalPadding: Double?
        let verticalPadding: Double?
        let minHeight: Double?
        let cornerRadius: Double?
        private enum CodingKeys: String, CodingKey {
            case text, selection, selectedText, fontSize, fontWeight, fontDesign, horizontalPadding, verticalPadding
            case minHeight, cornerRadius
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decodeIfPresent(RGB.self, forKey: .text)
            selection = try c.decodeIfPresent(RGB.self, forKey: .selection)
            selectedText = try c.decodeIfPresent(RGB.self, forKey: .selectedText)
            fontSize = try c.bounded(.fontSize, 10...24)
            fontWeight = try c.decodeIfPresent(FontWeight.self, forKey: .fontWeight)
            fontDesign = try c.decodeIfPresent(FontDesign.self, forKey: .fontDesign)
            horizontalPadding = try c.bounded(.horizontalPadding, 0...24)
            verticalPadding = try c.bounded(.verticalPadding, 0...12)
            minHeight = try c.bounded(.minHeight, 22...64)
            cornerRadius = try c.bounded(.cornerRadius, 2...20)
        }
    }

    struct Picker: Decodable, Sendable, Equatable {
        let background: RGB?
        let selection: RGB?
        let accent: RGB?
        let cornerRadius: Double?

        private enum CodingKeys: String, CodingKey { case background, selection, accent, cornerRadius }

        init(background: RGB?, selection: RGB?, accent: RGB?, cornerRadius: Double?) {
            self.background = background
            self.selection = selection
            self.accent = accent
            self.cornerRadius = cornerRadius
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            background = try c.decodeIfPresent(RGB.self, forKey: .background)
            selection = try c.decodeIfPresent(RGB.self, forKey: .selection)
            accent = try c.decodeIfPresent(RGB.self, forKey: .accent)
            cornerRadius = try c.bounded(.cornerRadius, 2...20)
        }
    }

    struct Preview: Decodable, Sendable, Equatable {
        let background: RGB?
        let text: RGB?
        let fontSize: Double?
        let fontWeight: FontWeight?
        let fontDesign: FontDesign?

        private enum CodingKeys: String, CodingKey { case background, text, fontSize, fontWeight, fontDesign }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            background = try c.decodeIfPresent(RGB.self, forKey: .background)
            text = try c.decodeIfPresent(RGB.self, forKey: .text)
            fontSize = try c.bounded(.fontSize, 10...28)
            fontWeight = try c.decodeIfPresent(FontWeight.self, forKey: .fontWeight)
            fontDesign = try c.decodeIfPresent(FontDesign.self, forKey: .fontDesign)
        }
    }

    struct Stack: Decodable, Sendable, Equatable {
        let background: RGB?
        let text: RGB?
        let selection: RGB?
    }

    struct Icons: Decodable, Sendable, Equatable {
        struct Style: Decodable, Sendable, Equatable {
            let size: Double?
            let tint: RGB?
            let monochrome: Bool?
            let icon: IntegrationIcon?
            let overrides: [String: IntegrationIcon]?

            private enum CodingKeys: String, CodingKey { case size, tint, monochrome, icon, overrides }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                size = try container.bounded(.size, 10...32)
                tint = try container.decodeIfPresent(RGB.self, forKey: .tint)
                monochrome = try container.decodeIfPresent(Bool.self, forKey: .monochrome)
                icon = try container.decodeIfPresent(IntegrationIcon.self, forKey: .icon)
                overrides = try container.decodeIfPresent([String: IntegrationIcon].self, forKey: .overrides)
                guard let overrides else { return }
                guard overrides.count <= 32, overrides.keys.allSatisfy(Self.isValidBundleID) else {
                    throw DecodingError.dataCorruptedError(forKey: .overrides, in: container,
                                                           debugDescription: "Invalid bundle icon overrides")
                }
            }

            func references(for bundleIdentifier: String?) -> [IntegrationIcon] {
                [bundleIdentifier.flatMap { overrides?[$0] }, icon].compactMap { $0 }
            }

            private static func isValidBundleID(_ value: String) -> Bool {
                let bytes = value.utf8
                return (1...255).contains(bytes.count)
                    && bytes.split(separator: 46, omittingEmptySubsequences: false).allSatisfy { segment in
                        !segment.isEmpty && segment.allSatisfy { byte in
                            byte == 45 || (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                        }
                    }
            }
        }

        let application: Style?
        let statusItem: Style?

        private enum CodingKeys: String, CodingKey { case application, statusItem }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            application = try values.decodeIfPresent(Style.self, forKey: .application)
            statusItem = try values.decodeIfPresent(Style.self, forKey: .statusItem)
            guard statusItem?.overrides == nil else {
                throw DecodingError.dataCorruptedError(forKey: .statusItem, in: values,
                                                       debugDescription: "Only application icons support overrides")
            }
        }

        var assetIDs: Set<String> {
            var references = [application?.icon, statusItem?.icon].compactMap { $0 }
            if let overrides = application?.overrides { references.append(contentsOf: overrides.values) }
            return Set(references.compactMap(\.asset))
        }
    }

    let palette: Palette?
    let panel: Panel?
    let search: Search?
    let row: Row?
    let picker: Picker?
    let preview: Preview?
    let stack: Stack?
    let icons: Icons?

    var panelBackground: RGB? { panel?.background ?? palette?.background }
    var panelGradientEnd: RGB? {
        panel?.gradientEnd ?? (panel?.background == nil ? palette?.gradientEnd : nil)
    }
    var panelOpacity: Double { panel?.opacity ?? palette?.opacity ?? 1 }
    var panelBorder: RGB? { panel?.border ?? palette?.border }
    var searchText: RGB? { search?.text ?? palette?.text }
    var previewText: RGB? { preview?.text ?? palette?.text }
    var resolvedPicker: Picker? {
        guard palette?.selection != nil || palette?.accent != nil else { return picker }
        return Picker(
            background: picker?.background,
            selection: picker?.selection ?? palette?.selection,
            accent: picker?.accent ?? palette?.accent,
            cornerRadius: picker?.cornerRadius
        )
    }

    func rowText(selected: Bool) -> RGB? {
        (selected ? row?.selectedText : row?.text) ?? palette?.text
    }

    var rowSelection: RGB? { row?.selection ?? palette?.selection }
    var stackSelection: RGB? { stack?.selection ?? palette?.selection }

    private enum CodingKeys: String, CodingKey { case palette, panel, search, row, picker, preview, stack, icons }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        palette = try container.decodeIfPresent(Palette.self, forKey: .palette)
        panel = try container.decodeIfPresent(Panel.self, forKey: .panel)
        search = try container.decodeIfPresent(Search.self, forKey: .search)
        row = try container.decodeIfPresent(Row.self, forKey: .row)
        picker = try container.decodeIfPresent(Picker.self, forKey: .picker)
        preview = try container.decodeIfPresent(Preview.self, forKey: .preview)
        stack = try container.decodeIfPresent(Stack.self, forKey: .stack)
        icons = try container.decodeIfPresent(Icons.self, forKey: .icons)
        if panel?.gradientEnd != nil && panelBackground == nil {
            throw DecodingError.dataCorruptedError(forKey: .panel, in: container, debugDescription: "Missing panel background")
        }
    }

    private struct Configuration: Decodable {
        let version: Int
        let theme: String?
        let actions: [String]?
    }
    private struct ThemeFile: Decodable {
        let version: Int
        let maccyXT: IntegrationTheme?
    }

    static func load(applicationSupportDirectory: URL = .applicationSupportDirectory) -> IntegrationTheme? {
        readSelection(applicationSupportDirectory: applicationSupportDirectory).theme
    }

    struct Selection: Sendable {
        let isOptedIn: Bool
        let theme: IntegrationTheme?

        static let disabled = Selection(isOptedIn: false, theme: nil)
        static let unavailable = Selection(isOptedIn: true, theme: nil)
    }

    // A selected file can be published or repaired while the panel is open.
    // Only a valid, explicit config enables continued reads in that session.
    static func readSelection(applicationSupportDirectory: URL = .applicationSupportDirectory) -> Selection {
        guard let (config, integrations) = readConfiguration(applicationSupportDirectory: applicationSupportDirectory) else {
            return .disabled
        }
        defer { close(integrations) }
        guard config.version == 1, let themeID = config.theme, IntegrationValues.isValidID(themeID) else { return .disabled }
        guard let themes = IntegrationFileReader.openChildDirectory("themes", of: integrations) else { return .unavailable }
        defer { close(themes) }
        guard let themeData = IntegrationFileReader.readFile(themeID + ".json", from: themes, limit: 64 * 1024),
              let file = try? JSONDecoder().decode(ThemeFile.self, from: themeData),
              file.version == 1, let theme = file.maccyXT,
              theme.palette != nil || theme.panel != nil || theme.search != nil || theme.row != nil ||
                theme.picker != nil || theme.preview != nil || theme.stack != nil || theme.icons != nil
        else { return .unavailable }
        return Selection(isOptedIn: true, theme: theme)
    }

    static func enabledActions(applicationSupportDirectory: URL = .applicationSupportDirectory) -> Set<String> {
        guard let (config, integrations) = readConfiguration(applicationSupportDirectory: applicationSupportDirectory) else { return [] }
        defer { close(integrations) }
        guard config.version == 1, let names = config.actions, names.count <= 8,
              names.allSatisfy({ IntegrationAction(rawValue: $0) != nil }) else { return [] }
        return Set(names)
    }

    private static func readConfiguration(applicationSupportDirectory: URL) -> (Configuration, Int32)? {
        guard let integrations = IntegrationFileReader.openIntegrations(in: applicationSupportDirectory,
                                                                         appDirectoryName: "MaccyXT") else { return nil }
        guard let configData = IntegrationFileReader.readFile("config.json", from: integrations, limit: 4 * 1024),
              let config = try? JSONDecoder().decode(Configuration.self, from: configData) else {
            close(integrations)
            return nil
        }
        return (config, integrations)
    }

}

private extension KeyedDecodingContainer {
    func bounded(_ key: Key, _ range: ClosedRange<Double>) throws -> Double? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        return try boundedRequired(key, range)
    }

    func boundedRequired(_ key: Key, _ range: ClosedRange<Double>) throws -> Double {
        let value = try decode(Double.self, forKey: key)
        guard range.contains(value) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Expected value in \(range)")
        }
        return value
    }
}
