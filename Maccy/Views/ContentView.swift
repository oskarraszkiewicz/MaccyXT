import SwiftData
import SwiftUI

extension IntegrationTheme.RGB {
  var color: Color { Color(red: red, green: green, blue: blue) }
}

extension IntegrationTheme.FontWeight {
  var swiftUI: Font.Weight {
    switch self {
    case .regular: .regular
    case .medium: .medium
    case .semibold: .semibold
    case .bold: .bold
    }
  }
}

extension IntegrationTheme.FontDesign {
  var swiftUI: Font.Design {
    switch self {
    case .default: .default
    case .rounded: .rounded
    case .serif: .serif
    case .monospaced: .monospaced
    }
  }
}

func integrationFont(
  size: Double?, weight: IntegrationTheme.FontWeight?, design: IntegrationTheme.FontDesign?,
  defaultWeight: Font.Weight = .regular, defaultSize: CGFloat? = nil
) -> Font? {
  guard size != nil || weight != nil || design != nil else { return nil }
  if let size = size.map({ CGFloat($0) }) ?? defaultSize {
    return .system(size: size, weight: weight?.swiftUI ?? defaultWeight, design: design?.swiftUI ?? .default)
  }
  return .system(.body, design: design?.swiftUI, weight: weight?.swiftUI ?? defaultWeight)
}

private struct IntegrationThemeKey: EnvironmentKey {
  static let defaultValue: IntegrationTheme? = nil
}

extension EnvironmentValues {
  var integrationTheme: IntegrationTheme? {
    get { self[IntegrationThemeKey.self] }
    set { self[IntegrationThemeKey.self] = newValue }
  }
}

struct ContentView: View {
  var integrationAppearance: IntegrationAppearance? = nil
  @State private var appState = AppState.shared
  @State private var modifierFlags = ModifierFlags()
  @State private var scenePhase: ScenePhase = .background

  @FocusState private var searchFocused: Bool

  var body: some View {
    let theme = integrationAppearance?.theme
    ZStack {
      if let theme, theme.panelBackground != nil || theme.panel?.pattern != nil || integrationAppearance?.artwork != nil {
        ThemedPanelBackground(theme: theme, artwork: integrationAppearance?.artwork)
      } else if #available(macOS 26.0, *) {
        GlassEffectView()
      } else {
        VisualEffectView()
      }

      if theme?.panelBorder != nil || appState.quickSearchOnlyMode {
        RoundedRectangle(
          cornerRadius: theme?.panel?.cornerRadius ?? (appState.quickSearchOnlyMode ? 20 : Popup.cornerRadius + Popup.horizontalPadding),
          style: .continuous
        )
          .stroke(theme?.panelBorder?.color ?? .white.opacity(0.22), lineWidth: 1)
          .padding(1)
          .allowsHitTesting(false)
      }

      if appState.characterPickerMode {
        CharacterPickerView(searchFocused: $searchFocused)
      } else if appState.colorPickerMode {
        ColorPickerView()
      } else {
        HistoryBrowserView(searchFocused: $searchFocused)
        .task {
          do {
            try await appState.history.loadIfNeeded()
          } catch is CancellationError {
            // Switching picker modes detaches this view, not the shared load.
          } catch {
            Storage.shared.report(error)
          }
        }
      }
    }
    .animation(.easeInOut(duration: 0.2), value: appState.searchVisible)
    .environment(appState)
    .environment(modifierFlags)
    .environment(\.integrationTheme, theme)
    .environment(\.integrationIconPixels, integrationAppearance?.iconPixels ?? [:])
    .environment(\.scenePhase, scenePhase)
    // FloatingPanel is not a scene, so let's implement custom scenePhase..
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
      if let window = $0.object as? NSWindow,
         let bundleIdentifier = Bundle.main.bundleIdentifier,
         window.identifier == NSUserInterfaceItemIdentifier(bundleIdentifier) {
        scenePhase = .active
        searchFocused = true
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
      if let window = $0.object as? NSWindow,
         let bundleIdentifier = Bundle.main.bundleIdentifier,
         window.identifier == NSUserInterfaceItemIdentifier(bundleIdentifier) {
        scenePhase = .background
      }
    }
  }
}

struct HistoryBrowserView: View {
  @FocusState.Binding var searchFocused: Bool
  @Environment(AppState.self) private var appState
  @Environment(\.integrationTheme) private var theme

  var body: some View {
    @Bindable var appState = appState

    KeyHandlingView(searchQuery: $appState.history.searchQuery, searchFocused: $searchFocused) {
      SlideoutView(controller: appState.preview) {
        VStack(spacing: 0) {
          HeaderView(controller: appState.preview, searchFocused: $searchFocused)

          VStack(alignment: .leading, spacing: 0) {
            HistoryListView(searchQuery: $appState.history.searchQuery, searchFocused: $searchFocused)

            if !appState.quickSearchOnlyMode {
              FooterView(footer: appState.footer)
            }
          }
          .animation(.default.speed(3), value: appState.history.items)
          .animation(.default.speed(3), value: appState.history.pasteStack?.id)
          .onAppear { searchFocused = true }
          .onMouseMove { appState.navigator.isKeyboardNavigating = false }
        }
        .padding(.horizontal, appState.quickSearchOnlyMode ? 0 : (theme?.panel?.horizontalPadding ?? Popup.horizontalPadding))
      } slideout: {
        SlideoutContentView()
      }
      .frame(minHeight: 0)
      .layoutPriority(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct ThemedPanelBackground: View {
  let theme: IntegrationTheme
  let artwork: CGImage?

  var body: some View {
    Canvas { context, size in
      let bounds = CGRect(origin: .zero, size: size)
      guard size.width.isFinite, size.height.isFinite, !bounds.isEmpty else { return }
      if let pattern = theme.panel?.pattern {
        drawPattern(pattern, in: bounds, context: context)
        return
      }
      if let color = theme.panelBackground?.color {
        let fill: GraphicsContext.Shading = if let end = theme.panelGradientEnd?.color {
          .linearGradient(Gradient(colors: [color, end]), startPoint: .zero,
                          endPoint: CGPoint(x: size.width, y: size.height))
        } else {
          .color(color)
        }
        context.fill(Path(bounds), with: fill)
      }
      if let artwork, let settings = theme.panel?.image {
        drawArtwork(artwork, settings: settings, in: bounds, context: context)
      }
    }
    .saturation(theme.panel?.saturation ?? 1)
    .brightness(theme.panel?.brightness ?? 0)
    .contrast(theme.panel?.contrast ?? 1)
    .blur(radius: theme.panel?.blur ?? 0)
    .opacity(theme.panelOpacity)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func drawArtwork(
    _ artwork: CGImage, settings: IntegrationTheme.Artwork,
    in bounds: CGRect, context: GraphicsContext
  ) {
    let source = CGSize(width: artwork.width, height: artwork.height)
    let image = context.resolve(Image(decorative: artwork, scale: 1))
    var clipped = context
    clipped.clip(to: Path(bounds))
    if settings.layout == .tile {
      let width = CGFloat(settings.tileSize)
      // Preserve aspect ratio without permitting unbounded repeated draws.
      let height = max(4, width * source.height / source.width)
      let columns = ceil(bounds.width / width)
      let rows = ceil(bounds.height / height)
      guard columns * rows <= 32_768 else { return }
      for row in 0..<Int(rows) {
        for column in 0..<Int(columns) {
          clipped.draw(image, in: CGRect(x: CGFloat(column) * width, y: CGFloat(row) * height,
                                        width: width, height: height))
        }
      }
      return
    }
    if settings.layout == .stretch {
      clipped.draw(image, in: bounds)
      return
    }
    let xScale = bounds.width / source.width
    let yScale = bounds.height / source.height
    let scale = settings.layout == .fill ? max(xScale, yScale) : min(xScale, yScale)
    let width = source.width * scale
    let height = source.height * scale
    clipped.draw(image, in: CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                  width: width, height: height))
  }

  private func drawPattern(_ pattern: IntegrationTheme.Pattern, in bounds: CGRect, context: GraphicsContext) {
    context.fill(Path(bounds), with: .color(pattern.first.color))
    let rotation = CGAffineTransform(rotationAngle: pattern.angle * .pi / 180)
    let area = bounds.applying(rotation.inverted())
    let size = CGFloat(pattern.cellSize)
    let columns = floor(area.minX / size)..<ceil(area.maxX / size)
    let rows = floor(area.minY / size)..<ceil(area.maxY / size)
    let count = columns.upperBound - columns.lowerBound
    guard count * (pattern.kind == .stripes ? 1 : rows.upperBound - rows.lowerBound) <= 32_768 else { return }
    var detail = Path()
    let diameter = size * pattern.density
    for x in Int(columns.lowerBound)..<Int(columns.upperBound) {
      let left = CGFloat(x) * size
      if pattern.kind == .stripes {
        detail.addRect(CGRect(x: left, y: area.minY, width: diameter, height: area.height))
        continue
      }
      for y in Int(rows.lowerBound)..<Int(rows.upperBound) {
        let top = CGFloat(y) * size
        if pattern.kind == .checker {
          if (x & 1) == (y & 1) { detail.addRect(CGRect(x: left, y: top, width: size, height: size)) }
        } else {
          let inset = (size - diameter) / 2
          detail.addEllipse(in: CGRect(x: left + inset, y: top + inset, width: diameter, height: diameter))
        }
      }
    }
    var rotated = context
    rotated.clip(to: Path(bounds))
    rotated.concatenate(rotation)
    rotated.fill(detail, with: .color(pattern.second.color))
  }
}
