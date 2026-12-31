import Foundation
import ImageIO

// This parser is for background image work only. It does not change the
// clipboard payload, follow URLs, or hand arbitrary documents to NSImage.
enum Base64ImageDecoder {
  static let maximumTextBytes = 12 * 1_024 * 1_024
  private static let maximumImageBytes = 8 * 1_024 * 1_024
  private static let maximumDimension = 16_384
  private static let maximumPixels = 40_000_000

  private static let imageTypes: [String: String] = [
    "png": "public.png", "jpeg": "public.jpeg", "gif": "com.compuserve.gif",
    "webp": "org.webmproject.webp", "tiff": "public.tiff",
    "heic": "public.heic", "heif": "public.heif"
  ]

  static func decode(_ textData: Data) -> Data? {
    guard !textData.isEmpty, textData.count <= maximumTextBytes else { return nil }
    return autoreleasepool {
      // Only ASCII whitespace is ignored, not arbitrary invalid characters.
      let bytes = textData.drop(while: isWhitespace).reversed()
        .drop(while: isWhitespace).reversed()
      var payload = Data(bytes)
      var declaredType: String?
      if payload.prefix(5).map({ $0 | 0x20 }) == Array("data:".utf8) {
        guard let comma = payload.prefix(64).firstIndex(of: 44),
              let header = String(data: payload[..<comma], encoding: .ascii)?.lowercased(),
              header.hasPrefix("data:image/"), header.hasSuffix(";base64") else { return nil }
        let subtype = String(header.dropFirst(11).dropLast(7))
        guard let type = imageTypes[subtype] else { return nil }
        declaredType = type
        payload = Data(payload[payload.index(after: comma)...])
      }

      var encoded = Data()
      encoded.reserveCapacity(min(payload.count, (maximumImageBytes + 2) / 3 * 4))
      for byte in payload {
        if isWhitespace(byte) { continue }
        guard sextet(byte) != nil || byte == 61,
              encoded.count < (maximumImageBytes + 2) / 3 * 4 else { return nil }
        encoded.append(byte)
      }
      guard !encoded.isEmpty, encoded.count.isMultiple(of: 4) else { return nil }
      let padding = encoded.suffix(2).reversed().prefix(while: { $0 == 61 }).count
      // Require standard, canonical padding, including zero unused bits.
      let contentCount = encoded.count - padding
      guard !encoded.prefix(contentCount).contains(61),
            let last = sextet(encoded[contentCount - 1]),
            (padding != 1 || last & 3 == 0),
            (padding != 2 || last & 15 == 0),
            encoded.count / 4 * 3 - padding <= maximumImageBytes,
            let imageData = Data(base64Encoded: encoded),
            imageData.count <= maximumImageBytes else { return nil }

      let options = [kCGImageSourceShouldCache: false] as CFDictionary
      guard let source = CGImageSourceCreateWithData(imageData as CFData, options),
            let type = CGImageSourceGetType(source) as String?,
            imageTypes.values.contains(type), declaredType == nil || declaredType == type,
            hasCompleteContainer(imageData, type: type),
            CGImageSourceGetStatus(source) == .statusComplete else { return nil }
      let frameCount = CGImageSourceGetCount(source)
      guard (1...256).contains(frameCount),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
            let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
            validDimensions(width: width.doubleValue, height: height.doubleValue) else { return nil }

      // Metadata alone may describe an invalid pixel stream. Validate only the
      // first frame at tiny output size, never create a full-sized bitmap here.
      let thumbnailOptions = [
        kCGImageSourceShouldCache: false,
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 1
      ] as CFDictionary
      guard CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) != nil,
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
      return imageData
    }
  }

  private static func validDimensions(width: Double, height: Double) -> Bool {
    width.isFinite && height.isFinite && width >= 1 && height >= 1 &&
      width <= Double(maximumDimension) && height <= Double(maximumDimension) &&
      width * height <= Double(maximumPixels)
  }

  private static func hasCompleteContainer(_ data: Data, type: String) -> Bool {
    // ImageIO tolerates missing end markers for these formats, even reporting
    // statusComplete. Do not turn that recovery behavior into a valid preview.
    switch type {
    case "public.png":
      return data.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130])
    case "public.jpeg": return data.suffix(2).elementsEqual([255, 217])
    case "com.compuserve.gif": return data.last == 59
    case "org.webmproject.webp":
      guard data.count >= 12 else { return false }
      let size = UInt64(data[4]) | UInt64(data[5]) << 8 | UInt64(data[6]) << 16 | UInt64(data[7]) << 24
      return size + 8 == UInt64(data.count)
    default: return true
    }
  }

  private static func isWhitespace(_ byte: UInt8) -> Bool {
    byte == 32 || (9...13).contains(byte)
  }

  private static func sextet(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 65...90: return byte - 65
    case 97...122: return byte - 97 + 26
    case 48...57: return byte - 48 + 52
    case 43: return 62
    case 47: return 63
    default: return nil
    }
  }
}
