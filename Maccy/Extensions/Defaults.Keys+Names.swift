import AppKit
import Defaults

struct StorageType {
  static let files = StorageType(types: [.fileURL])
  static let images = StorageType(types: [.png, .tiff, .jpeg, .heic, .webp])
  static let text = StorageType(types: [.html, .rtf, .string])
  static let all = StorageType(types: files.types + images.types + text.types)

  var types: [NSPasteboard.PasteboardType]
}

enum HistorySizeLimits {
  static let defaultValue = 500
  static let maximum = 10_000
}

extension Defaults.Keys {
  // UI Tests bundle preferences
  static let testingSuiteName = "\(Bundle.main.bundleIdentifier ?? "xyz.raszkiewicz.MaccyExtended").uitests"

  // When UI tests run with the `enable-testing` argument, window and pin
  // preferences are stored in a separate xcuitest bundle
  static let preferencesSuite: UserDefaults = {
    guard AppDelegate.isTesting else { return .standard }
    guard let suite = UserDefaults(suiteName: testingSuiteName) else {
      fatalError("Cannot create isolated testing preferences")
    }
    return suite
  }()

  static let clearOnQuit = Key<Bool>("clearOnQuit", default: false, suite: preferencesSuite)
  static let clearSystemClipboard = Key<Bool>("clearSystemClipboard", default: false, suite: preferencesSuite)
  static let clipboardCheckInterval = Key<Double>("clipboardCheckInterval", default: 0.5, suite: preferencesSuite)
  static let enabledPasteboardTypes = Key<Set<NSPasteboard.PasteboardType>>(
    "enabledPasteboardTypes", default: Set(StorageType.all.types), suite: preferencesSuite
  )
  static let highlightMatch = Key<HighlightMatch>("highlightMatch", default: .bold, suite: preferencesSuite)
  static let ignoreAllAppsExceptListed = Key<Bool>("ignoreAllAppsExceptListed", default: false, suite: preferencesSuite)
  static let ignoreEvents = Key<Bool>("ignoreEvents", default: false, suite: preferencesSuite)
  static let ignoreOnlyNextEvent = Key<Bool>("ignoreOnlyNextEvent", default: false, suite: preferencesSuite)
  static let ignoreRegexp = Key<[String]>("ignoreRegexp", default: [], suite: preferencesSuite)
  static let ignoredApps = Key<[String]>("ignoredApps", default: [], suite: preferencesSuite)
  static let ignoredPasteboardTypes = Key<Set<String>>(
    "ignoredPasteboardTypes",
    default: Set([
      "Pasteboard generator type",
      "com.agilebits.onepassword",
      "com.typeit4me.clipping",
      "de.petermaurer.TransientPasteboardType",
      "net.antelle.keeweb"
    ]),
    suite: preferencesSuite
  )
  static let imageMaxHeight = Key<Int>("imageMaxHeight", default: 40, suite: preferencesSuite)
  static let launchAtLogin = Key<Bool>("launchAtLogin", default: true, suite: preferencesSuite)
  static let menuIcon = Key<MenuIcon>("menuIcon", default: .maccy, suite: preferencesSuite)
  static let onboardingCompleted = Key<Bool>("onboardingCompleted", default: false, suite: preferencesSuite)
  static let pasteByDefault = Key<Bool>("pasteByDefault", default: true, suite: preferencesSuite)
  static let pasteAsHashAlgorithms = Key<Set<HashAlgorithm>>(
    "pasteAsHashAlgorithms", default: [.sha256], suite: preferencesSuite
  )
  static let replaceSpotlight = Key<Bool>("replaceSpotlight", default: false, suite: preferencesSuite)
  static let searchAccessMode = Key<SearchAccessMode>(
    "searchAccessMode", default: .applicationsAndFiles, suite: preferencesSuite
  )
  static let pinTo = Key<PinsPosition>("pinTo", default: .top, suite: preferencesSuite)
  static let popupPosition = Key<PopupPosition>("popupPosition", default: .cursor, suite: preferencesSuite)
  static let popupScreen = Key<Int>("popupScreen", default: 0, suite: preferencesSuite)
  static let publishApplet = Key<Bool>("publishApplet", default: false, suite: preferencesSuite)
  static let openPreviewAutomatically = Key<Bool>("openPreviewAutomatically", default: true, suite: preferencesSuite)
  static let previewDelay = Key<Int>("previewDelay", default: 1500, suite: preferencesSuite)
  static let removeFormattingByDefault = Key<Bool>("removeFormattingByDefault", default: false, suite: preferencesSuite)
  static let searchMode = Key<Search.Mode>("searchMode", default: .exact, suite: preferencesSuite)
  static let showFooter = Key<Bool>("showFooter", default: true, suite: preferencesSuite)
  static let showInStatusBar = Key<Bool>("showInStatusBar", default: true, suite: preferencesSuite)
  static let showRecentCopyInMenuBar = Key<Bool>("showRecentCopyInMenuBar", default: false, suite: preferencesSuite)
  static let showSearch = Key<Bool>("showSearch", default: true, suite: preferencesSuite)
  static let searchVisibility = Key<SearchVisibility>("searchVisibility", default: .always, suite: preferencesSuite)
  static let showSpecialSymbols = Key<Bool>("showSpecialSymbols", default: true, suite: preferencesSuite)
  static let size = Key<Int>("historySize", default: HistorySizeLimits.defaultValue, suite: preferencesSuite)
  static let sortBy = Key<Sorter.By>("sortBy", default: .lastCopiedAt, suite: preferencesSuite)
  static let suppressClearAlert = Key<Bool>("suppressClearAlert", default: false, suite: preferencesSuite)
  static let windowSize = Key<NSSize>("windowSize", default: NSSize(width: 450, height: 800), suite: preferencesSuite)
  static let windowPosition = Key<NSPoint>("windowPosition", default: NSPoint(x: 0.5, y: 0.8), suite: preferencesSuite)
  static let quickSearchWindowSize = Key<NSSize>(
    "quickSearchWindowSize", default: PopupPosition.spotlightSize(), suite: preferencesSuite
  )
  static let quickSearchWindowPosition = Key<NSPoint>(
    "quickSearchWindowPosition", default: .zero, suite: preferencesSuite
  )
  static let quickSearchWindowPositionSet = Key<Bool>(
    "quickSearchWindowPositionSet", default: false, suite: preferencesSuite
  )
  static let defaultCurrency = Key<String>(
    "defaultCurrency",
    default: Locale.current.currency?.identifier ?? "USD",
    suite: preferencesSuite
  )
  static let emojiSkinTone = Key<EmojiSkinTone>(
    EmojiSkinTone.preferenceKey, default: .standard, suite: preferencesSuite
  )
  static let showApplicationIcons = Key<Bool>("showApplicationIcons", default: false, suite: preferencesSuite)
  static let showHexColorSwatch = Key<Bool>("showHexColorSwatch", default: true, suite: preferencesSuite)
  static let previewWidth = Key<CGFloat>("previewWidth", default: 400, suite: preferencesSuite)
}
