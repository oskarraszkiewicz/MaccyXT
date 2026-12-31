import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum ColorPickerMode: String, CaseIterable, Identifiable {
  case wheel
  case hsb
  case rgb
  case hsl

  var id: Self { self }

  var title: String {
    switch self {
    case .wheel: "Wheel"
    case .hsb: "HSB"
    case .rgb: "RGB"
    case .hsl: "HSL"
    }
  }
}

struct ColorPickerView: View {
  @State private var selectedColor = ColorValue(red: 1, green: 0.2588, blue: 0.2706)
  @State private var representations: [ColorRepresentation] = []
  @State private var palettes = ColorPaletteStore.shared.allPalettes
  @State private var selectedPaletteID = ColorPaletteStore.basicPaletteID
  @State private var pickerMode: ColorPickerMode = .wheel
  @State private var showingNewPalette = false
  @State private var newPaletteName = ""

  private var selectedPalette: ColorPalette? {
    palettes.first { $0.id == selectedPaletteID }
  }

  private var modeSelector: some View {
    Picker("Color picker mode", selection: $pickerMode) {
      ForEach(ColorPickerMode.allCases) { mode in
        Text(LocalizedStringKey(mode.title)).tag(mode)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
  }

  private var titleRow: some View {
    HStack(spacing: 8) {
      Text("Color Picker")
        .font(.headline)
      Spacer(minLength: 4)
      Button {
        AppState.shared.pickColorFromScreen()
      } label: {
        Label("Pick from Screen", systemImage: "eyedropper")
      }
      .buttonStyle(.borderless)
      .help("quick_result_eyedropper_description")
    }
  }

  var body: some View {
    ScrollView(.vertical) {
      VStack(spacing: 12) {
      WindowDragArea()
        .frame(maxWidth: .infinity)
        .frame(height: 10)

      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) {
          titleRow
          modeSelector
        }
        VStack(spacing: 8) {
          titleRow
          modeSelector
        }
      }
      .padding(.horizontal, 16)

      RoundedRectangle(cornerRadius: 12)
        .fill(swiftUIColor(for: selectedColor))
        .frame(height: 72)
        .overlay {
          Text(representations.first?.value ?? "")
            .font(.system(.body, design: .monospaced).weight(.semibold))
            .foregroundStyle(.white)
            .shadow(radius: 2)
        }
        .padding(.horizontal, 16)

      Group {
        switch pickerMode {
        case .wheel:
          ColorWheelPicker(color: $selectedColor)
        case .hsb:
          colorSliders(mode: .hsb)
        case .rgb:
          colorSliders(mode: .rgb)
        case .hsl:
          colorSliders(mode: .hsl)
        }
      }
      .frame(minHeight: 190)

      HStack(spacing: 8) {
        Menu {
          ForEach(palettes) { palette in
            Button {
              selectedPaletteID = palette.id
            } label: {
              if palette.id == selectedPaletteID {
                Label(palette.displayName, systemImage: "checkmark")
              } else {
                Text(palette.displayName)
              }
            }
          }

          Divider()

          Button {
            newPaletteName = ""
            showingNewPalette = true
          } label: {
            Label("New Palette", systemImage: "plus")
          }

          if let selectedPalette, !selectedPalette.isBuiltIn {
            Button {
              addCurrentColor(to: selectedPalette)
            } label: {
              Label("Add Current Color", systemImage: "eyedropper")
            }

            Button(role: .destructive) {
              deleteSelectedPalette()
            } label: {
              Label("Delete Palette", systemImage: "trash")
            }
          }
        } label: {
          Label(selectedPalette?.displayName ?? NSLocalizedString("Palette", comment: ""), systemImage: "swatchpalette")
        }
        .menuStyle(.borderlessButton)

        if let selectedPalette, !selectedPalette.isBuiltIn {
          Button {
            addCurrentColor(to: selectedPalette)
          } label: {
            Image(systemName: "plus.circle")
          }
          .buttonStyle(.plain)
          .help("Add current color to this palette")
        }

        Spacer(minLength: 0)
      }
      .padding(.horizontal, 16)

      if let selectedPalette {
        ScrollView(.vertical) {
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 53), spacing: 8)],
            spacing: 8
          ) {
            ForEach(selectedPalette.colors) { color in
              Button {
                selectedColor = color.value
              } label: {
                Circle()
                  .fill(swiftUIColor(for: color.value))
                  .frame(width: 28, height: 28)
                  .overlay(Circle().stroke(.white.opacity(0.45), lineWidth: 1))
              }
              .buttonStyle(.plain)
              .help("\(displayName(for: color, in: selectedPalette)) · \(hex(for: color.value))")
              .modifier(PaletteColorEditing(
                color: color,
                palette: selectedPalette,
                palettes: palettes,
                onChange: { reloadPalettes(selecting: selectedPalette.id) }
              ))
            }
          }
          .padding(.horizontal, 24)
          .padding(.vertical, 2)
        }
        .frame(maxHeight: 118)
      }

      Divider()
        .padding(.horizontal, 16)

      VStack(spacing: 4) {
        ForEach(representations) { representation in
          Button {
            copy(representation.value)
          } label: {
            HStack {
              Text(representation.format.title)
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)
              Text(representation.value)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1)
              Spacer(minLength: 0)
              Image(systemName: "doc.on.doc")
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 16)
      }
      .padding(.bottom, 10)
    }
    .scrollIndicators(.automatic)
    .task {
      if let color = AppState.shared.colorPickerInitialColor {
        selectedColor = color
        AppState.shared.colorPickerInitialColor = nil
      }
      updateRepresentations()
    }
    .onChange(of: selectedColor) {
      updateRepresentations()
    }
    .onExitCommand {
      AppState.shared.popup.close()
    }
    .alert("New Color Palette", isPresented: $showingNewPalette) {
      TextField("Palette name", text: $newPaletteName)
      Button("Cancel", role: .cancel) {}
      Button("Create") {
        createPalette()
      }
    } message: {
      Text("The current color will be saved as the first color.")
    }
  }

  private func updateRepresentations() {
    representations = ColorUtility.representations(for: selectedColor)
  }

  private func createPalette() {
    guard let palette = ColorPaletteStore.shared.createPalette(
      name: newPaletteName,
      initialColor: selectedColor
    ) else {
      return
    }
    reloadPalettes(selecting: palette.id)
  }

  private func addCurrentColor(to palette: ColorPalette) {
    ColorPaletteStore.shared.addColor(selectedColor, to: palette.id)
    reloadPalettes(selecting: palette.id)
  }

  private func deleteSelectedPalette() {
    guard let palette = selectedPalette, !palette.isBuiltIn else { return }
    ColorPaletteStore.shared.deletePalette(id: palette.id)
    reloadPalettes(selecting: ColorPaletteStore.basicPaletteID)
  }

  private func reloadPalettes(selecting id: String? = nil) {
    palettes = ColorPaletteStore.shared.allPalettes
    if let id, palettes.contains(where: { $0.id == id }) {
      selectedPaletteID = id
    } else if !palettes.contains(where: { $0.id == selectedPaletteID }) {
      selectedPaletteID = ColorPaletteStore.basicPaletteID
    }
  }

  private func copy(_ value: String) {
    Clipboard.shared.copyInMaccy(value)
    AppState.shared.appDelegate?.showToast(String(localized: "Copied"))
  }

  private func displayName(for color: ColorPaletteColor, in palette: ColorPalette) -> String {
    guard palette.isBuiltIn else { return color.name }
    let key = "color_name_\(color.name.lowercased())"
    let localized = NSLocalizedString(key, comment: "")
    return localized == key ? color.name : localized
  }

  private func hex(for value: ColorValue) -> String {
    value.hexString
  }

  private func swiftUIColor(for value: ColorValue) -> Color {
    Color(red: value.red, green: value.green, blue: value.blue)
  }

  @ViewBuilder
  private func colorSliders(mode: ColorPickerMode) -> some View {
    VStack(spacing: 8) {
      switch mode {
      case .wheel:
        EmptyView()
      case .hsb:
        ColorSlider(
          title: "Hue",
          value: hsbHueBinding,
          range: 0...1,
          display: { "\(Int(($0 * 360).rounded()))°" }
        )
        ColorSlider(
          title: "Saturation",
          value: hsbSaturationBinding,
          range: 0...1,
          display: { "\(Int(($0 * 100).rounded()))%" }
        )
        ColorSlider(
          title: "Brightness",
          value: hsbBrightnessBinding,
          range: 0...1,
          display: { "\(Int(($0 * 100).rounded()))%" }
        )
      case .rgb:
        ColorSlider(title: "Red", value: redBinding, range: 0...1, display: channelLabel)
        ColorSlider(title: "Green", value: greenBinding, range: 0...1, display: channelLabel)
        ColorSlider(title: "Blue", value: blueBinding, range: 0...1, display: channelLabel)
      case .hsl:
        ColorSlider(
          title: "Hue",
          value: hslHueBinding,
          range: 0...1,
          display: { "\(Int(($0 * 360).rounded()))°" }
        )
        ColorSlider(
          title: "Saturation",
          value: hslSaturationBinding,
          range: 0...1,
          display: { "\(Int(($0 * 100).rounded()))%" }
        )
        ColorSlider(
          title: "Lightness",
          value: hslLightnessBinding,
          range: 0...1,
          display: { "\(Int(($0 * 100).rounded()))%" }
        )
      }
    }
    .padding(.horizontal, 24)
  }

  private var hsbHueBinding: Binding<Double> {
    Binding(
      get: { ColorPickerMath.rgbToHSV(selectedColor).hue },
      set: { updateHSB(hue: $0) }
    )
  }

  private var hsbSaturationBinding: Binding<Double> {
    Binding(
      get: { ColorPickerMath.rgbToHSV(selectedColor).saturation },
      set: { updateHSB(saturation: $0) }
    )
  }

  private var hsbBrightnessBinding: Binding<Double> {
    Binding(
      get: { ColorPickerMath.rgbToHSV(selectedColor).brightness },
      set: { updateHSB(brightness: $0) }
    )
  }

  private var redBinding: Binding<Double> {
    Binding(
      get: { selectedColor.red },
      set: { selectedColor = ColorValue(red: $0, green: selectedColor.green, blue: selectedColor.blue) }
    )
  }

  private var greenBinding: Binding<Double> {
    Binding(
      get: { selectedColor.green },
      set: { selectedColor = ColorValue(red: selectedColor.red, green: $0, blue: selectedColor.blue) }
    )
  }

  private var blueBinding: Binding<Double> {
    Binding(
      get: { selectedColor.blue },
      set: { selectedColor = ColorValue(red: selectedColor.red, green: selectedColor.green, blue: $0) }
    )
  }

  private var hslHueBinding: Binding<Double> {
    Binding(
      get: { ColorPickerMath.rgbToHSL(selectedColor).hue },
      set: { updateHSL(hue: $0) }
    )
  }

  private var hslSaturationBinding: Binding<Double> {
    Binding(
      get: { ColorPickerMath.rgbToHSL(selectedColor).saturation },
      set: { updateHSL(saturation: $0) }
    )
  }

  private var hslLightnessBinding: Binding<Double> {
    Binding(
      get: { ColorPickerMath.rgbToHSL(selectedColor).lightness },
      set: { updateHSL(lightness: $0) }
    )
  }

  private func updateHSB(
    hue: Double? = nil,
    saturation: Double? = nil,
    brightness: Double? = nil
  ) {
    let current = ColorPickerMath.rgbToHSV(selectedColor)
    selectedColor = ColorPickerMath.hsvToRGB(
      hue: hue ?? current.hue,
      saturation: saturation ?? current.saturation,
      brightness: brightness ?? current.brightness
    )
  }

  private func updateHSL(
    hue: Double? = nil,
    saturation: Double? = nil,
    lightness: Double? = nil
  ) {
    let current = ColorPickerMath.rgbToHSL(selectedColor)
    selectedColor = ColorPickerMath.hslToRGB(
      hue: hue ?? current.hue,
      saturation: saturation ?? current.saturation,
      lightness: lightness ?? current.lightness
    )
  }

  private func channelLabel(_ value: Double) -> String {
    "\(ColorValue.channel(value))"
  }
}

private struct PaletteColorEditing: ViewModifier {
  let color: ColorPaletteColor
  let palette: ColorPalette
  let palettes: [ColorPalette]
  let onChange: () -> Void

  private var destinationPalettes: [ColorPalette] {
    palettes.filter { !$0.isBuiltIn && $0.id != palette.id }
  }

  func body(content: Content) -> some View {
    if palette.isBuiltIn {
      content
    } else {
      content
        .onDrag {
          NSItemProvider(object: "\(palette.id)\n\(color.id)" as NSString)
        }
        .onDrop(
          of: [UTType.utf8PlainText.identifier],
          delegate: PaletteColorDropDelegate(
            targetColorID: color.id,
            paletteID: palette.id,
            onChange: onChange
          )
        )
        .contextMenu {
          if !destinationPalettes.isEmpty {
            Menu("Move to Palette") {
              ForEach(destinationPalettes) { destination in
                Button(destination.name) {
                  ColorPaletteStore.shared.moveColor(id: color.id, from: palette.id, to: destination.id)
                  onChange()
                }
              }
            }
          }
          Button("Remove Color", role: .destructive) {
            ColorPaletteStore.shared.removeColor(id: color.id, from: palette.id)
            onChange()
          }
        }
    }
  }
}

private struct PaletteColorDropDelegate: DropDelegate {
  let targetColorID: String
  let paletteID: String
  let onChange: () -> Void

  func validateDrop(info: DropInfo) -> Bool {
    info.hasItemsConforming(to: [UTType.utf8PlainText])
  }

  func performDrop(info: DropInfo) -> Bool {
    guard let provider = info.itemProviders(for: [UTType.utf8PlainText]).first else { return false }
    provider.loadObject(ofClass: NSString.self) { object, _ in
      guard let payload = object as? String,
            let separator = payload.firstIndex(of: "\n") else { return }
      let sourcePaletteID = String(payload[..<separator])
      let sourceColorID = String(payload[payload.index(after: separator)...])
      guard sourcePaletteID == paletteID else { return }
      DispatchQueue.main.async {
        ColorPaletteStore.shared.moveColor(id: sourceColorID, in: paletteID, before: targetColorID)
        onChange()
      }
    }
    return true
  }
}

private struct ColorSlider: View {
  let title: String
  @Binding var value: Double
  let range: ClosedRange<Double>
  let display: (Double) -> String

  var body: some View {
    HStack(spacing: 10) {
      Text(LocalizedStringKey(title))
        .foregroundStyle(.secondary)
        .frame(width: 82, alignment: .leading)
      Slider(value: $value, in: range)
      Text(display(value))
        .font(.system(.caption, design: .monospaced))
        .frame(width: 48, alignment: .trailing)
    }
  }
}

private struct ColorWheelPicker: View {
  @Binding var color: ColorValue

  var body: some View {
    let components = ColorPickerMath.rgbToHSV(color)

    ZStack {
      HueRing(hue: components.hue) { hue in
        color = ColorPickerMath.hsvToRGB(
          hue: hue,
          saturation: components.saturation,
          brightness: components.brightness
        )
      }

      SaturationBrightnessSquare(
        hue: components.hue,
        saturation: components.saturation,
        brightness: components.brightness
      ) { saturation, brightness in
        color = ColorPickerMath.hsvToRGB(
          hue: components.hue,
          saturation: saturation,
          brightness: brightness
        )
      }
    }
    .frame(width: 220, height: 220)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Color wheel")
  }
}

private struct HueRing: View {
  let hue: Double
  let onChange: (Double) -> Void

  private let colors: [Color] = [
    .red, .yellow, .green, .cyan, .blue, .purple, .red
  ]

  var body: some View {
    GeometryReader { geometry in
      let size = min(geometry.size.width, geometry.size.height)
      let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
      let radius = size / 2 - 16
      let markerAngle = hue * 2 * .pi - .pi / 2
      let marker = CGPoint(
        x: center.x + cos(markerAngle) * radius,
        y: center.y + sin(markerAngle) * radius
      )

      Circle()
        .stroke(
          AngularGradient(
            colors: colors,
            center: .center,
            startAngle: .degrees(-90),
            endAngle: .degrees(270)
          ),
          lineWidth: 28
        )
        .padding(16)
        .contentShape(Circle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { gesture in
              let dx = gesture.location.x - center.x
              let dy = gesture.location.y - center.y
              var value = (atan2(dy, dx) + .pi / 2) / (2 * .pi)
              if value < 0 { value += 1 }
              if value > 1 { value -= 1 }
              onChange(value)
            }
        )
        .overlay {
          Circle()
            .stroke(.white, lineWidth: 3)
            .background(Circle().fill(.black.opacity(0.15)))
            .frame(width: 18, height: 18)
            .position(marker)
            .shadow(radius: 2)
            .allowsHitTesting(false)
        }
    }
  }
}

private struct SaturationBrightnessSquare: View {
  let hue: Double
  let saturation: Double
  let brightness: Double
  let onChange: (Double, Double) -> Void

  var body: some View {
    GeometryReader { geometry in
      let markerX = saturation * geometry.size.width
      let markerY = (1 - brightness) * geometry.size.height

      RoundedRectangle(cornerRadius: 8)
        .fill(
          LinearGradient(
            colors: [.white, Color(hue: hue, saturation: 1, brightness: 1)],
            startPoint: .leading,
            endPoint: .trailing
          )
        )
        .overlay {
          RoundedRectangle(cornerRadius: 8)
            .fill(
              LinearGradient(
                colors: [.clear, .black],
                startPoint: .top,
                endPoint: .bottom
              )
            )
        }
        .overlay {
          Circle()
            .stroke(.white, lineWidth: 2)
            .background(Circle().fill(.black.opacity(0.15)))
            .frame(width: 16, height: 16)
            .position(x: markerX, y: markerY)
            .shadow(radius: 2)
            .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { gesture in
              let newSaturation = min(max(gesture.location.x / geometry.size.width, 0), 1)
              let newBrightness = min(max(1 - gesture.location.y / geometry.size.height, 0), 1)
              onChange(newSaturation, newBrightness)
            }
        )
    }
    .frame(width: 128, height: 128)
  }
}

private enum ColorPickerMath {
  struct HSV {
    let hue: Double
    let saturation: Double
    let brightness: Double
  }

  struct HSL {
    let hue: Double
    let saturation: Double
    let lightness: Double
  }

  static func rgbToHSV(_ color: ColorValue) -> HSV {
    let maximum = max(color.red, max(color.green, color.blue))
    let minimum = min(color.red, min(color.green, color.blue))
    let difference = maximum - minimum
    let hue: Double

    if difference == 0 {
      hue = 0
    } else if maximum == color.red {
      hue = ((color.green - color.blue) / difference).truncatingRemainder(dividingBy: 6) / 6
    } else if maximum == color.green {
      hue = ((color.blue - color.red) / difference + 2) / 6
    } else {
      hue = ((color.red - color.green) / difference + 4) / 6
    }

    return HSV(
      hue: hue < 0 ? hue + 1 : hue,
      saturation: maximum == 0 ? 0 : difference / maximum,
      brightness: maximum
    )
  }

  static func hsvToRGB(hue: Double, saturation: Double, brightness: Double) -> ColorValue {
    guard saturation > 0 else {
      return ColorValue(red: brightness, green: brightness, blue: brightness)
    }

    let position = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
    let sector = Int(position.rounded(.down))
    let fraction = position - Double(sector)
    let p = brightness * (1 - saturation)
    let q = brightness * (1 - saturation * fraction)
    let t = brightness * (1 - saturation * (1 - fraction))

    switch sector {
    case 0: return ColorValue(red: brightness, green: t, blue: p)
    case 1: return ColorValue(red: q, green: brightness, blue: p)
    case 2: return ColorValue(red: p, green: brightness, blue: t)
    case 3: return ColorValue(red: p, green: q, blue: brightness)
    case 4: return ColorValue(red: t, green: p, blue: brightness)
    default: return ColorValue(red: brightness, green: p, blue: q)
    }
  }

  static func rgbToHSL(_ color: ColorValue) -> HSL {
    let maximum = max(color.red, max(color.green, color.blue))
    let minimum = min(color.red, min(color.green, color.blue))
    let lightness = (maximum + minimum) / 2
    guard maximum != minimum else {
      return HSL(hue: 0, saturation: 0, lightness: lightness)
    }

    let difference = maximum - minimum
    let saturation = lightness > 0.5
      ? difference / (2 - maximum - minimum)
      : difference / (maximum + minimum)
    let hue: Double
    if maximum == color.red {
      hue = (color.green - color.blue) / difference + (color.green < color.blue ? 6 : 0)
    } else if maximum == color.green {
      hue = (color.blue - color.red) / difference + 2
    } else {
      hue = (color.red - color.green) / difference + 4
    }

    return HSL(hue: hue / 6, saturation: saturation, lightness: lightness)
  }

  static func hslToRGB(hue: Double, saturation: Double, lightness: Double) -> ColorValue {
    guard saturation > 0 else {
      return ColorValue(red: lightness, green: lightness, blue: lightness)
    }

    let q = lightness < 0.5
      ? lightness * (1 + saturation)
      : lightness + saturation - lightness * saturation
    let p = 2 * lightness - q
    return ColorValue(
      red: hueComponent(p, q, hue + 1 / 3),
      green: hueComponent(p, q, hue),
      blue: hueComponent(p, q, hue - 1 / 3)
    )
  }

  private static func hueComponent(_ p: Double, _ q: Double, _ input: Double) -> Double {
    var value = input
    if value < 0 { value += 1 }
    if value > 1 { value -= 1 }
    if value < 1 / 6 { return p + (q - p) * 6 * value }
    if value < 1 / 2 { return q }
    if value < 2 / 3 { return p + (q - p) * (2 / 3 - value) * 6 }
    return p
  }
}
