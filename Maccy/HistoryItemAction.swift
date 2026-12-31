import AppKit.NSEvent
import CryptoKit
import Defaults

enum HistoryItemAction {
  case unknown
  case copy
  case paste
  case pasteWithoutFormatting

  static func forSelection(_ flags: NSEvent.ModifierFlags) -> Self {
    Self(flags.isEmpty ? .command : flags)
  }

  init(_ modifierFlags: NSEvent.ModifierFlags) {  // swiftlint:disable:this cyclomatic_complexity
    switch modifierFlags {
    case .command where !Defaults[.pasteByDefault]:
      self = .copy
    case .command where Defaults[.pasteByDefault] && !Defaults[.removeFormattingByDefault]:
      self = .paste
    case .command where Defaults[.pasteByDefault] && Defaults[.removeFormattingByDefault]:
      self = .pasteWithoutFormatting
    case .option where !Defaults[.pasteByDefault] && !Defaults[.removeFormattingByDefault]:
      self = .paste
    case .option where !Defaults[.pasteByDefault] && Defaults[.removeFormattingByDefault]:
      self = .pasteWithoutFormatting
    case .option where Defaults[.pasteByDefault] && !Defaults[.removeFormattingByDefault]:
      self = .copy
    case .option where Defaults[.pasteByDefault] && Defaults[.removeFormattingByDefault]:
      self = .copy
    case [.option, .shift] where !Defaults[.pasteByDefault] && !Defaults[.removeFormattingByDefault]:
      self = .pasteWithoutFormatting
    case [.option, .shift] where !Defaults[.pasteByDefault] && Defaults[.removeFormattingByDefault]:
      self = .paste
    case [.command, .shift] where Defaults[.pasteByDefault] && !Defaults[.removeFormattingByDefault]:
      self = .pasteWithoutFormatting
    case [.command, .shift] where Defaults[.pasteByDefault] && Defaults[.removeFormattingByDefault]:
      self = .paste
    default:
      self = .unknown
    }
  }
}

enum HashAlgorithm: String, CaseIterable, Identifiable, Defaults.Serializable {
  case md5
  case sha1
  case sha256
  case sha384
  case sha512

  var id: Self { self }

  var title: String {
    switch self {
    case .md5: return "MD5"
    case .sha1: return "SHA-1"
    case .sha256: return "SHA-256"
    case .sha384: return "SHA-384"
    case .sha512: return "SHA-512"
    }
  }

  func digest(_ data: Data) -> Data {
    switch self {
    case .md5: return Data(Insecure.MD5.hash(data: data))
    case .sha1: return Data(Insecure.SHA1.hash(data: data))
    case .sha256: return Data(SHA256.hash(data: data))
    case .sha384: return Data(SHA384.hash(data: data))
    case .sha512: return Data(SHA512.hash(data: data))
    }
  }
}

enum PasteAsFormat: CaseIterable, Hashable {
  case plainText
  case withoutFormatting
  case withoutMetadata
  case html
  case rtf
  case png
  case jpeg
  case webp
  case base64
  case base64URI
  case hash(HashAlgorithm)
  case qrCode

  static var allCases: [Self] {
    [
      .plainText,
      .withoutFormatting,
      .withoutMetadata,
      .html,
      .rtf,
      .png,
      .jpeg,
      .webp,
      .base64,
      .base64URI,
      .hash(.md5),
      .hash(.sha1),
      .hash(.sha256),
      .hash(.sha384),
      .hash(.sha512),
      .qrCode
    ]
  }

  var title: String {
    switch self {
    case .plainText: return NSLocalizedString("Plain Text", comment: "")
    case .withoutFormatting: return NSLocalizedString("paste_as_without_formatting", comment: "")
    case .withoutMetadata: return NSLocalizedString("paste_as_without_metadata", comment: "")
    case .html: return "HTML"
    case .rtf: return "RTF"
    case .png: return "PNG"
    case .jpeg: return "JPEG"
    case .webp: return "WebP"
    case .base64: return "Base64"
    case .base64URI: return NSLocalizedString("paste_as_base64_uri", comment: "")
    case .hash(let algorithm):
      return String(
        format: NSLocalizedString("paste_as_hash", comment: ""),
        algorithm.title
      )
    case .qrCode: return NSLocalizedString("paste_as_qr_code", comment: "")
    }
  }

  var shortcutCharacter: Character? {
    switch self {
    case .plainText: return "1"
    case .withoutFormatting: return "2"
    case .withoutMetadata: return "3"
    case .html: return "4"
    case .rtf: return "5"
    case .png: return "6"
    case .jpeg: return "7"
    case .webp: return "8"
    case .base64, .base64URI, .hash, .qrCode: return nil
    }
  }

  var usesImageRepresentation: Bool {
    switch self {
    case .png, .jpeg, .webp, .base64URI, .withoutMetadata: return true
    default: return false
    }
  }
}
