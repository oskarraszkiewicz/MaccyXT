import AppKit
import ImageIO
import XCTest
@testable import Maccy

final class Base64ImageDecoderTests: XCTestCase {
  func testRawBase64AndASCIIWhitespacePreserveOriginalImageBytes() throws {
    let png = try makeImage(type: "public.png")
    XCTAssertEqual(decode(png.base64EncodedString()), png)
    let wrapped = png.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
    XCTAssertEqual(decode(" \t\r\n" + wrapped + "\u{000B}\u{000C}"), png)
  }

  func testStrictDataURLSupportsCaseInsensitiveHeaderAndPayloadWhitespace() throws {
    let png = try makeImage(type: "public.png")
    XCTAssertEqual(decode(" DATA:IMAGE/PNG;BASE64,\n" + png.base64EncodedString() + "\n"), png)
    let jpeg = try makeImage(type: "public.jpeg")
    XCTAssertEqual(decode("data:image/jpeg;base64," + jpeg.base64EncodedString()), jpeg)
  }

  func testGIFAndTIFFAreRasterImages() throws {
    for (type, subtype) in [("com.compuserve.gif", "gif"), ("public.tiff", "tiff")] {
      let data = try makeImage(type: type)
      XCTAssertEqual(decode("data:image/\(subtype);base64," + data.base64EncodedString()), data)
    }
  }

  func testRejectsWrongMIMEAndUnapprovedOrParameterizedHeaders() throws {
    let encoded = try makeImage(type: "public.png").base64EncodedString()
    for header in ["data:image/jpeg;base64,", "data:text/plain;base64,", "data:image/svg+xml;base64,",
                   "data:application/pdf;base64,", "data:image/png;charset=utf-8;base64,",
                   "data:image/png;name=x;base64,", "data:image/png,", "data:image/jpg;base64,",
                   "data:image/png;base64 ;base64,"] {
      XCTAssertNil(decode(header + encoded), header)
    }
  }

  func testRejectsGarbageNonASCIIAndNonImagePayloads() throws {
    let encoded = try makeImage(type: "public.png").base64EncodedString()
    for value in ["", " \n\t", "https://example.com/image.png", "prefix " + encoded,
                  encoded + " trailing", "!" + encoded, "_" + encoded, "-" + encoded,
                  "\u{00A0}" + encoded, encoded + "\u{200B}", String(encoded.dropLast()),
                  "=AAA", "A===", "AA=A", "AB==", "AAB=", "===="] {
      XCTAssertNil(decode(value), String(value.prefix(50)))
    }
    for value in ["hello", "<svg xmlns='http://www.w3.org/2000/svg'/>", "%PDF-1.7\n"] {
      XCTAssertNil(decode(Data(value.utf8).base64EncodedString()))
    }
    XCTAssertNil(Base64ImageDecoder.decode(Data([0xFF, 0xFE, 0x41, 0x41])))
  }

  func testRejectsTruncatedOrHeaderOnlyImages() throws {
    for type in ["public.png", "public.jpeg", "com.compuserve.gif", "public.tiff"] {
      let data = try makeImage(type: type)
      XCTAssertNil(decode(data.prefix(data.count / 2).base64EncodedString()), type)
      XCTAssertNil(decode(data.prefix(8).base64EncodedString()), type)
      XCTAssertNil(decode(data.dropLast().base64EncodedString()), type)
    }
  }

  func testRejectsEncodedAndDecodedByteLimits() {
    XCTAssertNil(Base64ImageDecoder.decode(Data(repeating: 32, count: Base64ImageDecoder.maximumTextBytes + 1)))
    // This is below the text limit but decodes to one byte above 8 MiB.
    let oversized = Data(repeating: 65, count: 8 * 1_024 * 1_024 + 1).base64EncodedData()
    XCTAssertLessThan(oversized.count, Base64ImageDecoder.maximumTextBytes)
    XCTAssertNil(Base64ImageDecoder.decode(oversized))
  }

  func testAcceptsBoundedMultiframeImageButRejectsExcessiveFrameCount() throws {
    let png = try makeImage(type: "public.png")
    let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    for frameCount in [2, 257] {
      let data = NSMutableData()
      let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
        data, "public.tiff" as CFString, frameCount, nil
      ))
      for _ in 0..<frameCount { CGImageDestinationAddImage(destination, image, nil) }
      XCTAssertTrue(CGImageDestinationFinalize(destination))
      let generated = try XCTUnwrap(CGImageSourceCreateWithData(data, nil))
      XCTAssertEqual(CGImageSourceGetCount(generated), frameCount)
      XCTAssertEqual(Base64ImageDecoder.decode((data as Data).base64EncodedData()) != nil, frameCount == 2)
    }
  }

  func testRejectsExcessiveDimensionsAndPixelCountBeforeDecoding() throws {
    let png = try makeImage(type: "public.png")
    for (width, height) in [(16_385, 1), (1, 16_385), (6_400, 6_400), (0, 1)] {
      var altered = png
      writeUInt32(UInt32(width), to: &altered, at: 16)
      writeUInt32(UInt32(height), to: &altered, at: 20)
      // Keep IHDR's checksum valid so this exercises declared dimensions,
      // not merely a damaged PNG header. No large bitmap is allocated.
      writeUInt32(crc32(altered[12..<29]), to: &altered, at: 29)
      XCTAssertNil(decode(altered.base64EncodedString()), "\(width)x\(height)")
    }
  }

  private func decode(_ value: String) -> Data? {
    Base64ImageDecoder.decode(Data(value.utf8))
  }

  private func makeImage(type: String) throws -> Data {
    let space = CGColorSpaceCreateDeviceRGB()
    let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                        bytesPerRow: 8, space: space,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
    let image = try XCTUnwrap(context.makeImage())
    let data = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
  }

  private func writeUInt32(_ value: UInt32, to data: inout Data, at index: Int) {
    data.replaceSubrange(index..<(index + 4), with: [
      UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
      UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)
    ])
  }

  private func crc32(_ bytes: Data.SubSequence) -> UInt32 {
    var crc = UInt32.max
    for byte in bytes {
      crc ^= UInt32(byte)
      for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xEDB88320 : 0) }
    }
    return crc ^ UInt32.max
  }
}
