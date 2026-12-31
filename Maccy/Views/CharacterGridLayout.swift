import AppKit

/// Constant-size geometry. No attributes or view objects for off-screen rows.
struct CharacterGridLayout {
  let width: CGFloat
  let height: CGFloat
  private let columns: Int
  private let cellWidth: CGFloat
  private let sections: [(count: Int, top: CGFloat)]

  init(width: CGFloat, counts: [Int]) {
    self.width = width
    let available = max(54, width - 24)
    columns = max(1, Int((available + 6) / 60))
    cellWidth = (available - CGFloat(columns - 1) * 6) / CGFloat(columns)
    var top: CGFloat = 12
    var sections: [(Int, CGFloat)] = []
    for count in counts {
      sections.append((count, top))
      if count > 0 { top += 24 + CGFloat((count + columns - 1) / columns) * 52 + 12 }
    }
    self.sections = sections
    height = top
  }

  func frame(at path: IndexPath) -> NSRect {
    NSRect(
      x: 12 + CGFloat(path.item % columns) * (cellWidth + 6),
      y: sections[path.section].top + 24 + CGFloat(path.item / columns) * 52,
      width: cellWidth, height: 46
    )
  }

  func headerFrame(section: Int) -> NSRect? {
    guard sections.indices.contains(section), sections[section].count > 0 else { return nil }
    return NSRect(x: 12, y: sections[section].top, width: max(0, width - 24), height: 24)
  }

  func items(in rect: NSRect) -> [IndexPath] {
    var result: [IndexPath] = []
    for (section, geometry) in sections.enumerated() where geometry.count > 0 {
      let gridTop = geometry.top + 24
      let firstRow = max(0, Int(floor((rect.minY - gridTop) / 52)))
      let lastRow = max(0, Int(ceil((rect.maxY - gridTop) / 52)))
      let start = min(geometry.count, firstRow * columns)
      let end = min(geometry.count, lastRow * columns)
      for item in start..<max(start, end) { result.append(IndexPath(item: item, section: section)) }
    }
    return result
  }
}
