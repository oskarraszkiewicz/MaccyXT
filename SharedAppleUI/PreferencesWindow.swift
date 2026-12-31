import AppKit
import SwiftUI

@MainActor
final class PreferencesWindow: NSObject, ObservableObject, NSToolbarDelegate {
    struct Pane {
        let id: NSToolbarItem.Identifier
        let title: String
        let subtitle: String
        let image: NSImage?
    }

    struct Navigation {
        let selected: NSToolbarItem.Identifier
        let visited: Set<NSToolbarItem.Identifier>
    }

    @Published private(set) var navigation: Navigation
    private let identifier: String
    private let appName: String
    fileprivate let panes: [Pane]
    private weak var window: NSWindow?

    init(identifier: String, appName: String, panes: [Pane]) {
        precondition(!panes.isEmpty && Set(panes.map(\.id)).count == panes.count)
        self.identifier = identifier
        self.appName = appName
        self.panes = panes
        navigation = Navigation(selected: panes[0].id, visited: [panes[0].id])
    }

    static func preferredWidth(titles: [String], minimum: CGFloat) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
        let titleWidth = titles.reduce(CGFloat.zero) {
            $0 + ($1 as NSString).size(withAttributes: attributes).width
        }
        return max(minimum, ceil(titleWidth + CGFloat(titles.count) * 24 + 40))
    }

    func makeWindow<Content: View>(_ rootView: Content, minimumSize: CGSize, preferredSize: CGSize,
                                   delegate: NSWindowDelegate? = nil) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: rootView))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = delegate
        self.window = window

        let toolbar = NSToolbar(identifier: identifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .preference
        reflectSelection()

        window.contentMinSize = minimumSize
        let available = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.size
        window.setContentSize(NSSize(
            width: max(minimumSize.width, min(preferredSize.width, available.map { $0.width - 48 } ?? preferredSize.width)),
            height: max(minimumSize.height, min(preferredSize.height, available.map { $0.height - 110 } ?? preferredSize.height))
        ))
        window.center()
        return window
    }

    func show(pane: NSToolbarItem.Identifier? = nil) {
        guard let window else { return }
        if let pane { select(pane) }
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace] + panes.map(\.id) + [.flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        panes.map(\.id)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = panes.first(where: { $0.id == identifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = pane.title
        item.paletteLabel = pane.subtitle
        item.toolTip = pane.subtitle
        item.image = pane.image
        item.target = self
        item.action = #selector(selectItem(_:))
        return item
    }

    @objc private func selectItem(_ sender: NSToolbarItem) {
        select(sender.itemIdentifier)
    }

    private func select(_ id: NSToolbarItem.Identifier) {
        if id != navigation.selected, panes.contains(where: { $0.id == id }),
           window?.makeFirstResponder(nil) == true {
            navigation = Navigation(selected: id, visited: navigation.visited.union([id]))
        }
        reflectSelection()
    }

    private func reflectSelection() {
        let id = navigation.selected
        window?.toolbar?.selectedItemIdentifier = id
        if let title = panes.first(where: { $0.id == id })?.title {
            window?.title = "\(title) – \(appName)"
        }
    }
}

struct PreferencesPaneStack<Content: View>: View {
    @ObservedObject var window: PreferencesWindow
    @ViewBuilder let content: (NSToolbarItem.Identifier) -> Content

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(window.panes.map(\.id), id: \.self) { id in
                if window.navigation.visited.contains(id) {
                    let selected = window.navigation.selected == id
                    content(id)
                        .opacity(selected ? 1 : 0)
                        .allowsHitTesting(selected)
                        .accessibilityHidden(!selected)
                        .disabled(!selected)
                }
            }
        }
    }
}
