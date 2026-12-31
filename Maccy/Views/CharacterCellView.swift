import AppKit

final class CharacterCellView: NSView {
  struct Style: Equatable {
    let background: CGColor?
    let selection: CGColor?
    let accent: CGColor?
    let cornerRadius: CGFloat

    init(theme: IntegrationTheme.Picker? = nil) {
      func color(_ value: IntegrationTheme.RGB?) -> CGColor? {
        value.map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1).cgColor }
      }
      background = color(theme?.background)
      selection = color(theme?.selection)
      accent = color(theme?.accent)
      cornerRadius = theme?.cornerRadius ?? 8
    }
  }

  var select: ((UnicodeCharacter) -> Void)?
  var copy: ((UnicodeCharacter) -> Void)?
  var showVariants: ((UnicodeCharacter) -> Void)?
  var showVariantsFromCell: ((UnicodeCharacter, NSView) -> Void)?
  var toggleFavorite: ((UnicodeCharacter) -> Void)?
  var removeRecent: ((UnicodeCharacter) -> Void)?
  var style = Style() {
    didSet {
      if oldValue != style { needsDisplay = true }
    }
  }
  private var character: UnicodeCharacter?
  private var favorite = false
  private var isRecent = false
  private var glyph: CGImage?
  private var glyphKey: CharacterGlyphRenderer.Key?
  private var renderTask: Task<Void, Never>?
  private var renderGeneration = 0
  private var pressed = false
  private var pressedAccessory = false
  private let glyphLayer = CALayer()
  private let accessoryLayer = CAShapeLayer()
  private static let star: CGPath = {
    let path = CGMutablePath()
    for point in 0..<10 {
      let angle = CGFloat.pi / 2 + CGFloat(point) * .pi / 5
      let radius: CGFloat = point.isMultiple(of: 2) ? 4.5 : 2
      let position = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
      if point == 0 { path.move(to: position) } else { path.addLine(to: position) }
    }
    path.closeSubpath()
    return path
  }()
  private var accessoryRect: NSRect {
    NSRect(x: bounds.maxX - 18, y: bounds.maxY - 18, width: 18, height: 18)
  }
  private var accessoryHitRect: NSRect {
    // Keep the variants target close to the chevron, away from the glyph.
    character?.hasVariants == true ? accessoryRect.insetBy(dx: 3, dy: 3) : accessoryRect
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = style.cornerRadius
    glyphLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    accessoryLayer.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "hidden": NSNull()]
    glyphLayer.contentsGravity = .resizeAspect
    layer?.addSublayer(glyphLayer)
    layer?.addSublayer(accessoryLayer)
    setAccessibilityRole(.button)
    setAccessibilityElement(false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    renderTask?.cancel()
  }

  override var wantsUpdateLayer: Bool { true }

  override func layout() {
    super.layout()
    updateLayer()
  }

  override func updateLayer() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    layer?.cornerRadius = style.cornerRadius
    layer?.backgroundColor = (pressed ? style.selection : style.background)
      ?? NSColor.white.withAlphaComponent(pressed ? 0.16 : 0.07).cgColor
    let size = CharacterGlyphRenderer.pointSize
    glyphLayer.frame = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    glyphLayer.contents = glyph
    accessoryLayer.frame = accessoryRect
    accessoryLayer.isHidden = character == nil
    let accent = style.accent ?? NSColor.secondaryLabelColor.cgColor
    accessoryLayer.strokeColor = accent
    accessoryLayer.fillColor = favorite ? accent : nil
    accessoryLayer.lineWidth = 1
    if character?.hasVariants == true {
      let path = CGMutablePath()
      path.move(to: CGPoint(x: 6, y: 10.5))
      path.addLine(to: CGPoint(x: 9, y: 7.5))
      path.addLine(to: CGPoint(x: 12, y: 10.5))
      accessoryLayer.path = path
      accessoryLayer.fillColor = nil
    } else {
      var translation = CGAffineTransform(translationX: 9, y: 9)
      accessoryLayer.path = Self.star.copy(using: &translation)
    }
  }

  func configure(_ character: UnicodeCharacter?, favorite: Bool, isRecent: Bool = false) {
    guard self.character != character || self.favorite != favorite || self.isRecent != isRecent else { return }
    let changed = self.character?.value != character?.value
    self.character = character
    self.favorite = favorite
    self.isRecent = isRecent
    pressed = false
    pressedAccessory = false
    if changed {
      releaseGlyph()
    }
    setAccessibilityElement(character != nil)
    setAccessibilityLabel(character?.name)
    toolTip = character.map { "\($0.name)  U+\($0.codepoints)" }
    var actions = [NSAccessibilityCustomAction(name: NSLocalizedString("Copy", comment: "")) { [weak self] in
      guard let self, self.character != nil else { return false }
      self.copyCharacter()
      return true
    }, NSAccessibilityCustomAction(name: NSLocalizedString(favorite ? "Unpin" : "Pin", comment: "")) { [weak self] in
      guard let self, self.character != nil else { return false }
      self.pinCharacter()
      return true
    }]
    if isRecent {
      actions.append(NSAccessibilityCustomAction(name: NSLocalizedString("Remove from Recently Used", comment: "")) { [weak self] in
        guard let self, self.character != nil else { return false }
        self.removeFromRecentlyUsed()
        return true
      })
    }
    if character?.hasVariants == true {
      actions.append(NSAccessibilityCustomAction(name: NSLocalizedString("Show Variants", comment: "")) { [weak self] in
        guard let self, self.character != nil else { return false }
        self.variantsAction()
        return true
      })
    }
    setAccessibilityCustomActions(character == nil ? [] : actions)
    needsDisplay = true
  }

  func prepareGlyph(using renderer: CharacterGlyphRenderer) {
    guard let character else { return }
    let key = CharacterGlyphRenderer.Key(
      value: character.value, scale: window?.backingScaleFactor ?? 2,
      lightText: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
      fitToCell: character.group == "Text Emoticons"
    )
    guard glyphKey != key else { return }
    releaseGlyph()
    glyphKey = key
    let generation = renderGeneration
    renderTask = Task { [weak self] in
      do {
        let image = try await renderer.image(for: key)
        try Task.checkCancellation()
        guard let self, self.renderGeneration == generation else { return }
        self.glyph = image
        self.renderTask = nil
        self.needsDisplay = true
      } catch {
        guard let self, self.renderGeneration == generation else { return }
        self.glyphKey = nil
        self.renderTask = nil
      }
    }
  }

  func releaseGlyph() {
    renderGeneration += 1
    renderTask?.cancel()
    renderTask = nil
    glyphKey = nil
    glyph = nil
    glyphLayer.contents = nil
  }

  func resetForReuse() {
    releaseGlyph()
    configure(nil, favorite: false)
    isRecent = false
    select = nil
    copy = nil
    showVariants = nil
    showVariantsFromCell = nil
    toggleFavorite = nil
    removeRecent = nil
  }

  override func mouseDown(with event: NSEvent) {
    guard character != nil else { return }
    pressed = true
    pressedAccessory = accessoryHitRect.contains(convert(event.locationInWindow, from: nil))
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    guard pressed else { return }
    pressed = false
    let wasPressedAccessory = pressedAccessory
    pressedAccessory = false
    needsDisplay = true
    let point = convert(event.locationInWindow, from: nil)
    guard bounds.contains(point) else { return }
    if wasPressedAccessory {
      if accessoryHitRect.contains(point) { accessoryAction() }
    } else {
      insertCharacter()
    }
  }

  override func accessibilityPerformPress() -> Bool {
    guard character != nil else { return false }
    insertCharacter()
    return true
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard character != nil else { return nil }
    let menu = NSMenu()
    add("Insert", action: #selector(insertCharacter), to: menu)
    add("Copy", action: #selector(copyCharacter), to: menu)
    if character?.hasVariants == true { add("Show Variants", action: #selector(variantsAction), to: menu) }
    if isRecent {
      menu.addItem(.separator())
      add("Remove from Recently Used", action: #selector(removeFromRecentlyUsed), to: menu)
    }
    menu.addItem(.separator())
    add(favorite ? "Unpin" : "Pin", action: #selector(pinCharacter), to: menu)
    return menu
  }

  private func add(_ title: String, action: Selector, to menu: NSMenu) {
    let item = NSMenuItem(title: NSLocalizedString(title, comment: ""), action: action, keyEquivalent: "")
    item.target = self
    menu.addItem(item)
  }

  @objc private func insertCharacter() { if let character { select?(character) } }
  @objc private func copyCharacter() { if let character { copy?(character) } }
  @objc private func variantsAction() {
    guard let character else { return }
    if let showVariantsFromCell {
      showVariantsFromCell(character, self)
    } else {
      showVariants?(character)
    }
  }
  @objc private func pinCharacter() { if let character { toggleFavorite?(character) } }
  @objc private func removeFromRecentlyUsed() { if let character { removeRecent?(character) } }
  @objc private func accessoryAction() {
    if character?.hasVariants == true { variantsAction() } else { pinCharacter() }
  }
}
