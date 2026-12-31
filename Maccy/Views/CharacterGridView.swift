import SwiftUI

struct CharacterGridView: NSViewRepresentable {
  let model: CharacterPickerModel
  let favorites: [UnicodeCharacter]
  let recents: [UnicodeCharacter]
  let isSearching: Bool
  let select: (UnicodeCharacter) -> Void
  let copy: (UnicodeCharacter) -> Void
  let showVariants: (UnicodeCharacter, NSView) -> Void
  let toggleFavorite: (UnicodeCharacter) -> Void
  let removeRecent: (UnicodeCharacter) -> Void
  @Environment(\.integrationTheme) private var integrationTheme

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.horizontalScrollElasticity = .none
    let document = CharacterGridDocumentView()
    scroll.documentView = document
    context.coordinator.attach(document, scroll: scroll)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.update(
      self, identity: "\(model.generation):\(isSearching)",
      theme: integrationTheme?.resolvedPicker
    )
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) { coordinator.detach() }

  @MainActor
  final class Coordinator {
    private var parent: CharacterGridView
    private var favoriteValues: Set<String>
    private weak var document: CharacterGridDocumentView?
    private var observer: NSObjectProtocol?
    private var identity = ""
    private let renderer = CharacterGlyphRenderer()

    init(_ parent: CharacterGridView) {
      self.parent = parent
      favoriteValues = Set(parent.favorites.map(\.value))
    }

    func attach(_ document: CharacterGridDocumentView, scroll: NSScrollView) {
      self.document = document
      document.configure = { [weak self] cell, path in self?.configure(cell, at: path) }
      parent.model.onPageChange = { [weak self] in self?.refresh() }
      scroll.contentView.postsBoundsChangedNotifications = true
      observer = NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.refresh(reloadVisibleCells: false) } }
    }

    func detach() {
      if let observer { NotificationCenter.default.removeObserver(observer) }
      observer = nil
      parent.model.onPageChange = nil
      document?.removeAllCells()
      document?.configure = nil
      document?.enclosingScrollView?.documentView = nil
      document = nil
      Task { [renderer] in await renderer.removeAll() }
    }

    func update(_ parent: CharacterGridView, identity: String, theme: IntegrationTheme.Picker?) {
      self.parent = parent
      favoriteValues = Set(parent.favorites.map(\.value))
      document?.updateTheme(theme)
      if self.identity != identity {
        self.identity = identity
        document?.enclosingScrollView?.contentView.scroll(to: .zero)
      }
      refresh()
    }

    private func refresh(reloadVisibleCells: Bool = true) {
      guard let document, let scroll = document.enclosingScrollView else { return }
      let counts = [parent.isSearching ? 0 : parent.favorites.count,
                    parent.isSearching ? 0 : parent.recents.count, parent.model.count]
      let titles = ["Favorites", "Recently Used", parent.isSearching ? "Results" : "Emoji & Characters"]
      document.update(
        width: scroll.contentSize.width, counts: counts, titles: titles, reloadVisibleCells: reloadVisibleCells
      )
      if let last = document.visiblePaths.last, last.section == 2,
         let first = document.visiblePaths.first(where: { $0.section == 2 }) {
        parent.model.request(visibleRange: first.item..<(last.item + 1))
      }
    }

    private func configure(_ cell: CharacterCellView, at path: IndexPath) {
      let character: UnicodeCharacter?
      switch path.section {
      case 0: character = parent.favorites.indices.contains(path.item) ? parent.favorites[path.item] : nil
      case 1: character = parent.recents.indices.contains(path.item) ? parent.recents[path.item] : nil
      default: character = parent.model.item(at: path.item)
      }
      let isRecent = path.section == 1
      cell.configure(
        character,
        favorite: character.map { favoriteValues.contains($0.value) } ?? false,
        isRecent: isRecent
      )
      cell.select = parent.select
      cell.copy = parent.copy
      cell.showVariantsFromCell = parent.showVariants
      cell.toggleFavorite = parent.toggleFavorite
      cell.removeRecent = isRecent ? parent.removeRecent : nil
      cell.prepareGlyph(using: renderer)
    }
  }
}

/// A small pool of views positioned in a virtual document. Unlike NSCollectionView,
/// it doesn't prepare several additional screens of layer-backed cells.
final class CharacterGridDocumentView: NSView {
  var configure: ((CharacterCellView, IndexPath) -> Void)?
  private(set) var cells: [IndexPath: CharacterCellView] = [:]
  private var pool: [CharacterCellView] = []
  private var headers: [Int: NSTextField] = [:]
  private var theme: IntegrationTheme.Picker?
  private var cellStyle = CharacterCellView.Style()
  private var updating = false

  override var isFlipped: Bool { true }
  private(set) var visiblePaths: [IndexPath] = []
  var retainedCellCount: Int { cells.count + pool.count }

  func updateTheme(_ theme: IntegrationTheme.Picker?) {
    guard self.theme != theme else { return }
    self.theme = theme
    cellStyle = CharacterCellView.Style(theme: theme)
    for cell in cells.values { cell.style = cellStyle }
  }

  func update(width: CGFloat, counts: [Int], titles: [String], reloadVisibleCells: Bool = true) {
    guard !updating else { return }
    updating = true
    defer { updating = false }
    let geometry = CharacterGridLayout(width: width, counts: counts)
    let size = NSSize(width: width, height: geometry.height)
    if frame.size != size { setFrameSize(size) }
    let viewport = visibleRect.insetBy(dx: 0, dy: -52)
    let paths = geometry.items(in: viewport)
    let pathsChanged = paths != visiblePaths
    let wanted = Set(paths)
    for path in Array(cells.keys) where !wanted.contains(path) {
      if let cell = cells.removeValue(forKey: path) {
        cell.removeFromSuperview()
        cell.resetForReuse()
        pool.append(cell)
      }
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    for path in paths {
      let cell: CharacterCellView
      if let existing = cells[path] {
        cell = existing
        if reloadVisibleCells { configure?(cell, path) }
      } else {
        cell = pool.popLast() ?? CharacterCellView()
        cell.style = cellStyle
        cells[path] = cell
        addSubview(cell)
        configure?(cell, path)
      }
      let frame = geometry.frame(at: path)
      if cell.frame != frame { cell.frame = frame }
    }
    // Resizing must not leave an old, larger viewport's cell pool resident.
    if pool.count > 14 { pool.removeFirst(pool.count - 14) }
    for section in counts.indices {
      if let frame = geometry.headerFrame(section: section), frame.intersects(viewport) {
        let label = headers[section] ?? NSTextField(labelWithString: "")
        if headers[section] == nil {
          label.font = .systemFont(ofSize: 11, weight: .semibold)
          label.textColor = .secondaryLabelColor
          headers[section] = label
          addSubview(label)
        }
        label.stringValue = NSLocalizedString(titles[section], comment: "")
        label.frame = frame
      } else {
        headers.removeValue(forKey: section)?.removeFromSuperview()
      }
    }
    if pathsChanged {
      visiblePaths = paths
      var accessible: [NSView] = []
      for section in counts.indices {
        if let header = headers[section] { accessible.append(header) }
        accessible += paths.filter { $0.section == section }.compactMap { cells[$0] }
      }
      setAccessibilityChildren(accessible)
    }
  }

  func removeAllCells() {
    for cell in Array(cells.values) + pool {
      cell.resetForReuse()
      cell.removeFromSuperview()
    }
    cells.removeAll()
    pool.removeAll()
    headers.values.forEach { $0.removeFromSuperview() }
    headers.removeAll()
    visiblePaths.removeAll()
    setAccessibilityChildren([])
  }
}
