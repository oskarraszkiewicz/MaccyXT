import Cocoa

class About {
  private let authorCredits = NSAttributedString(
    string: NSLocalizedString("about_author_credits", comment: ""),
    attributes: [NSAttributedString.Key.foregroundColor: NSColor.labelColor]
  )

  private let originalAuthorCredits = NSAttributedString(
    string: NSLocalizedString("about_original_author_credits", comment: ""),
    attributes: [NSAttributedString.Key.foregroundColor: NSColor.labelColor]
  )

  private let familyCredits = NSAttributedString(
    string: NSLocalizedString("about_family_credits", comment: ""),
    attributes: [NSAttributedString.Key.foregroundColor: NSColor.labelColor]
  )

  private var links: NSMutableAttributedString {
    let string = NSMutableAttributedString(string: "GitHub",
                                           attributes: [NSAttributedString.Key.foregroundColor: NSColor.labelColor])
    string.addAttribute(.link, value: "https://github.com/oskarraszkiewicz/MaccyXT", range: NSRange(location: 0, length: 6))
    return string
  }

  private var credits: NSMutableAttributedString {
    let credits = NSMutableAttributedString(string: "",
                                            attributes: [NSAttributedString.Key.foregroundColor: NSColor.labelColor])
    credits.append(links)
    credits.append(NSAttributedString(string: "\n\n"))
    credits.append(authorCredits)
    credits.append(NSAttributedString(string: "\n"))
    credits.append(originalAuthorCredits)
    credits.append(NSAttributedString(string: "\n\n"))
    credits.append(familyCredits)
    credits.setAlignment(.center, range: NSRange(location: 0, length: credits.length))
    return credits
  }

  @objc
  func openAbout(_ sender: NSMenuItem?) {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.orderFrontStandardAboutPanel(options: [NSApplication.AboutPanelOptionKey.credits: credits])
  }
}
