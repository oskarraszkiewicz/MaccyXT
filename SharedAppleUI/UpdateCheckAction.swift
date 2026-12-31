import AppKit
import Sparkle

/// One manual update command with native menu validation supplied by Sparkle.
@MainActor
struct UpdateCheckAction {
    let controller: SPUStandardUpdaterController

    func perform() {
        controller.checkForUpdates(nil)
    }

    func menuItem(title: String) -> NSMenuItem {
        let item = NSMenuItem(
            title: title, action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: ""
        )
        item.target = controller
        return item
    }
}
