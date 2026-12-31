import Foundation
import Defaults

struct ColorPaletteColor: Codable, Hashable, Identifiable {
  let name: String
  let value: ColorValue

  var id: String { "\(name):\(value.red):\(value.green):\(value.blue)" }
}

struct ColorPalette: Codable, Hashable, Identifiable {
  let id: String
  let name: String
  let colors: [ColorPaletteColor]
  let isBuiltIn: Bool

  var displayName: String {
    guard isBuiltIn, id == ColorPaletteStore.basicPaletteID else { return name }
    return NSLocalizedString("color_palette_basic", comment: "")
  }
}

final class ColorPaletteStore {
  static let shared = ColorPaletteStore()
  static let basicPaletteID = "basic"

  private let defaults: UserDefaults
  private let defaultsKey = "colorPicker.customPalettes"
  private(set) var customPalettes: [ColorPalette]

  init(defaults: UserDefaults = Defaults.Keys.preferencesSuite) {
    self.defaults = defaults
    customPalettes = defaults.decodeJSON([ColorPalette].self, forKey: defaultsKey) ?? []
  }

  var allPalettes: [ColorPalette] {
    Self.builtInPalettes + customPalettes
  }

  @discardableResult
  func createPalette(name: String, initialColor: ColorValue? = nil) -> ColorPalette? {
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty,
          !allPalettes.contains(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }) else {
      return nil
    }

    let palette = ColorPalette(
      id: UUID().uuidString,
      name: trimmedName,
      colors: initialColor.map { [ColorPaletteColor(name: Self.displayName(for: $0), value: $0)] } ?? [],
      isBuiltIn: false
    )
    customPalettes.append(palette)
    persist()
    return palette
  }

  func addColor(_ color: ColorValue, to paletteID: String) {
    guard let index = customPalettes.firstIndex(where: { $0.id == paletteID }) else { return }
    let name = Self.displayName(for: color, existingNames: customPalettes[index].colors.map(\.name))
    let entry = ColorPaletteColor(name: name, value: color)
    guard !customPalettes[index].colors.contains(where: { $0.value == color }) else { return }

    let palette = customPalettes[index]
    customPalettes[index] = ColorPalette(
      id: palette.id,
      name: palette.name,
      colors: palette.colors + [entry],
      isBuiltIn: false
    )
    persist()
  }

  func deletePalette(id: String) {
    customPalettes.removeAll { $0.id == id }
    persist()
  }

  func removeColor(id colorID: String, from paletteID: String) {
    guard let index = customPalettes.firstIndex(where: { $0.id == paletteID }) else { return }
    let palette = customPalettes[index]
    let colors = palette.colors.filter { $0.id != colorID }
    guard colors.count != palette.colors.count else { return }
    customPalettes[index] = ColorPalette(
      id: palette.id,
      name: palette.name,
      colors: colors,
      isBuiltIn: false
    )
    persist()
  }

  func moveColor(id colorID: String, in paletteID: String, before targetID: String) {
    guard let paletteIndex = customPalettes.firstIndex(where: { $0.id == paletteID }) else { return }
    let palette = customPalettes[paletteIndex]
    guard let sourceIndex = palette.colors.firstIndex(where: { $0.id == colorID }),
          let targetIndex = palette.colors.firstIndex(where: { $0.id == targetID }),
          sourceIndex != targetIndex else { return }

    var colors = palette.colors
    let color = colors.remove(at: sourceIndex)
    let insertionIndex = targetIndex
    colors.insert(color, at: insertionIndex)
    customPalettes[paletteIndex] = ColorPalette(
      id: palette.id,
      name: palette.name,
      colors: colors,
      isBuiltIn: false
    )
    persist()
  }

  func moveColor(id colorID: String, from sourcePaletteID: String, to targetPaletteID: String) {
    guard sourcePaletteID != targetPaletteID,
          let sourceIndex = customPalettes.firstIndex(where: { $0.id == sourcePaletteID }),
          let targetIndex = customPalettes.firstIndex(where: { $0.id == targetPaletteID }),
          let color = customPalettes[sourceIndex].colors.first(where: { $0.id == colorID }),
          !customPalettes[targetIndex].colors.contains(where: { $0.value == color.value }) else { return }

    let targetPalette = customPalettes[targetIndex]
    let movedColor = ColorPaletteColor(
      name: Self.displayName(for: color.value, existingNames: targetPalette.colors.map(\.name)),
      value: color.value
    )
    removeColor(id: colorID, from: sourcePaletteID)

    guard let refreshedTargetIndex = customPalettes.firstIndex(where: { $0.id == targetPaletteID }) else { return }
    let refreshedTarget = customPalettes[refreshedTargetIndex]
    customPalettes[refreshedTargetIndex] = ColorPalette(
      id: refreshedTarget.id,
      name: refreshedTarget.name,
      colors: refreshedTarget.colors + [movedColor],
      isBuiltIn: false
    )
    persist()
  }

  private func persist() {
    defaults.setJSON(customPalettes, forKey: defaultsKey)
  }

  private static func displayName(for color: ColorValue, existingNames: [String] = []) -> String {
    let hex = color.hexString
    guard existingNames.contains(hex) else { return hex }

    var suffix = 2
    while existingNames.contains("\(hex) \(suffix)") {
      suffix += 1
    }
    return "\(hex) \(suffix)"
  }

  private static func palette(
    id: String,
    name: String,
    colors: [(String, String)]
  ) -> ColorPalette {
    ColorPalette(
      id: id,
      name: name,
      colors: colors.map { colorName, hex in
        ColorPaletteColor(name: colorName, value: ColorUtility.parse(hex)!)
      },
      isBuiltIn: true
    )
  }

  // Sources: https://github.com/catppuccin/catppuccin,
  // https://github.com/dracula/dracula-theme, https://github.com/nordtheme/nord,
  // https://github.com/morhetz/gruvbox, https://ethanschoonover.com/solarized/
  private static let builtInPalettes: [ColorPalette] = [
    palette(
      id: basicPaletteID,
      name: "Basic",
      colors: [
        ("Red", "#FF0000"), ("Orange", "#FFA500"), ("Yellow", "#FFFF00"),
        ("Green", "#008000"), ("Lime", "#00FF00"), ("Cyan", "#00FFFF"),
        ("Blue", "#0000FF"), ("Purple", "#800080"), ("Pink", "#FFC0CB"),
        ("White", "#FFFFFF"), ("Gray", "#808080"), ("Black", "#000000")
      ]
    ),
    palette(
      id: "catppuccin-latte",
      name: "Catppuccin Latte",
      colors: [
        ("Rosewater", "#DC8A78"), ("Flamingo", "#DD7878"), ("Pink", "#EA76CB"),
        ("Mauve", "#8839EF"), ("Red", "#D20F39"), ("Maroon", "#E64553"),
        ("Peach", "#FE640B"), ("Yellow", "#DF8E1D"), ("Green", "#40A02B"),
        ("Teal", "#179299"), ("Sky", "#04A5E5"), ("Sapphire", "#209FB5"),
        ("Blue", "#1E66F5"), ("Lavender", "#7287FD")
      ]
    ),
    palette(
      id: "catppuccin-frappe",
      name: "Catppuccin Frappé",
      colors: [
        ("Rosewater", "#F2D5CF"), ("Flamingo", "#EEBEBE"), ("Pink", "#F4B8E4"),
        ("Mauve", "#CA9EE6"), ("Red", "#E78284"), ("Maroon", "#EA999C"),
        ("Peach", "#EF9F76"), ("Yellow", "#E5C890"), ("Green", "#A6D189"),
        ("Teal", "#81C8BE"), ("Sky", "#99D1DB"), ("Sapphire", "#85C1DC"),
        ("Blue", "#8CAAEE"), ("Lavender", "#BABBF1")
      ]
    ),
    palette(
      id: "catppuccin-macchiato",
      name: "Catppuccin Macchiato",
      colors: [
        ("Rosewater", "#F4DBD6"), ("Flamingo", "#F0C6C6"), ("Pink", "#F5BDE6"),
        ("Mauve", "#C6A0F6"), ("Red", "#ED8796"), ("Maroon", "#EE99A0"),
        ("Peach", "#F5A97F"), ("Yellow", "#EED49F"), ("Green", "#A6DA95"),
        ("Teal", "#8BD5CA"), ("Sky", "#91D7E3"), ("Sapphire", "#7DC4E4"),
        ("Blue", "#8AADF4"), ("Lavender", "#B7BDF8")
      ]
    ),
    palette(
      id: "catppuccin-mocha",
      name: "Catppuccin Mocha",
      colors: [
        ("Rosewater", "#F5E0E6"), ("Flamingo", "#F2CDCD"), ("Pink", "#F5C2E7"),
        ("Mauve", "#CBA6F7"), ("Red", "#F38BA8"), ("Maroon", "#EBA0AC"),
        ("Peach", "#FAB387"), ("Yellow", "#F9E2AF"), ("Green", "#A6E3A1"),
        ("Teal", "#94E2D5"), ("Sky", "#89DCEB"), ("Sapphire", "#74C7EC"),
        ("Blue", "#89B4FA"), ("Lavender", "#B4BEFE")
      ]
    ),
    palette(
      id: "dracula",
      name: "Dracula",
      colors: [
        ("Background", "#282A36"), ("Current Line", "#44475A"), ("Foreground", "#F8F8F2"),
        ("Comment", "#6272A4"), ("Cyan", "#8BE9FD"), ("Green", "#50FA7B"),
        ("Orange", "#FFB86C"), ("Pink", "#FF79C6"), ("Purple", "#BD93F9"),
        ("Red", "#FF5555"), ("Yellow", "#F1FA8C")
      ]
    ),
    palette(
      id: "nord",
      name: "Nord",
      colors: [
        ("Nord 0", "#2E3440"), ("Nord 1", "#3B4252"), ("Nord 2", "#434C5E"),
        ("Nord 3", "#4C566A"), ("Nord 4", "#D8DEE9"), ("Nord 5", "#E5E9F0"),
        ("Nord 6", "#ECEFF4"), ("Nord 7", "#8FBCBB"), ("Nord 8", "#88C0D0"),
        ("Nord 9", "#81A1C1"), ("Nord 10", "#5E81AC"), ("Nord 11", "#BF616A"),
        ("Nord 12", "#D08770"), ("Nord 13", "#EBCB8B"), ("Nord 14", "#A3BE8C"),
        ("Nord 15", "#B48EAD")
      ]
    ),
    palette(
      id: "gruvbox",
      name: "Gruvbox",
      colors: [
        ("Dark 0", "#282828"), ("Dark 1", "#3C3836"), ("Dark 2", "#504945"),
        ("Dark 3", "#665C54"), ("Gray", "#928374"), ("Light 1", "#EBDBB2"),
        ("Light 2", "#D5C4A1"), ("Red", "#CC241D"), ("Green", "#98971A"),
        ("Yellow", "#D79921"), ("Blue", "#458588"), ("Purple", "#B16286"),
        ("Aqua", "#689D6A"), ("Orange", "#D65D0E")
      ]
    ),
    palette(
      id: "solarized",
      name: "Solarized",
      colors: [
        ("Base 03", "#002B36"), ("Base 02", "#073642"), ("Base 01", "#586E75"),
        ("Base 00", "#657B83"), ("Base 0", "#839496"), ("Base 1", "#93A1A1"),
        ("Base 2", "#EEE8D5"), ("Base 3", "#FDF6E3"), ("Yellow", "#B58900"),
        ("Orange", "#CB4B16"), ("Red", "#DC322F"), ("Magenta", "#D33682"),
        ("Violet", "#6C71C4"), ("Blue", "#268BD2"), ("Cyan", "#2AA198"),
        ("Green", "#859900")
      ]
    )
  ]
}
