import SwiftUI

struct AppImageView: View {
  let appImage: ApplicationImage
  let size: CGSize
  @Environment(\.integrationTheme) private var theme
  @Environment(\.integrationIconPixels) private var pixels

  var body: some View {
    if let style = theme?.icons?.application {
      let themedSize = style.size.map { CGFloat($0) }
      let image = IntegrationIconPresentation.replacement(for: style, bundleIdentifier: appImage.bundleIdentifier,
                                                          size: themedSize ?? size.width, pixels: pixels) ?? appImage.nsImage
      Image(nsImage: image)
        .renderingMode(IntegrationIconPresentation.usesTemplate(image, style: style) ? .template : .original)
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: themedSize ?? size.width, height: themedSize ?? size.height)
        .integrationIconTint(style.tint)
    } else {
      Image(nsImage: appImage.nsImage)
        .resizable()
        .frame(width: size.width, height: size.height)
    }
  }
}

extension View {
  @ViewBuilder
  func integrationIconTint(_ color: IntegrationTheme.RGB?) -> some View {
    if let color { foregroundStyle(color.color) } else { self }
  }
}

private struct IntegrationIconPixelsKey: EnvironmentKey {
  static let defaultValue: [String: CGImage] = [:]
}

extension EnvironmentValues {
  var integrationIconPixels: [String: CGImage] {
    get { self[IntegrationIconPixelsKey.self] }
    set { self[IntegrationIconPixelsKey.self] = newValue }
  }
}

enum IntegrationIconPresentation {
  static let applicationDirectoryName = "MaccyXT"

  static func readPixels(_ ids: Set<String>) -> [String: CGImage] {
    var assets: [String: CGImage] = [:]
    for id in ids.sorted() {
      guard !Task.isCancelled else { break }
      assets[id] = IntegrationIconReader.pixels(for: id, applicationDirectoryName: applicationDirectoryName)
    }
    return assets
  }

  @MainActor
  static func image(for reference: IntegrationIcon, size: CGFloat, pixels: [String: CGImage]) -> NSImage? {
    guard let id = reference.asset else {
      return IntegrationIconReader.image(for: reference, applicationDirectoryName: applicationDirectoryName, size: size)
    }
    guard let bitmap = pixels[id] else { return nil }
    let factor = size / CGFloat(max(bitmap.width, bitmap.height))
    let image = NSImage(cgImage: bitmap, size: CGSize(width: CGFloat(bitmap.width) * factor,
                                                    height: CGFloat(bitmap.height) * factor))
    image.isTemplate = reference.isTemplate
    return image
  }

  @MainActor
  static func replacement(for style: IntegrationTheme.Icons.Style, bundleIdentifier: String? = nil,
                          size: CGFloat, pixels: [String: CGImage]) -> NSImage? {
    for reference in style.references(for: bundleIdentifier) {
      if let image = image(for: reference, size: size, pixels: pixels) { return image }
    }
    return nil
  }

  static func usesTemplate(_ image: NSImage, style: IntegrationTheme.Icons.Style) -> Bool {
    style.tint != nil || (style.monochrome ?? image.isTemplate)
  }
}
