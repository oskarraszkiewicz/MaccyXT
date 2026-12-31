import SwiftUI

private struct PasteStackPreviewItemView: View {
  var stack: PasteStack
  var item: HistoryItemDecorator

  var body: some View {
    PasteStackItemView(
      stack: stack,
      item: item,
      index: nil,
      isSelected: false
    )
  }
}

struct PasteStackPreviewView: View {
  private static let padding = 2.0

  var pasteStack: PasteStack
  @State var pasteStackListHeight: CGFloat = 0
  @Environment(\.integrationTheme) private var integrationTheme

  private var background: AnyShapeStyle {
    if let color = integrationTheme?.stack?.background?.color {
      return AnyShapeStyle(color)
    }
    return AnyShapeStyle(.fill.tertiary)
  }

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(Array(pasteStack.items.enumerated()), id: \.element.id) { (index, element) in
          PasteStackPreviewItemView(
            stack: pasteStack,
            item: element
          )
          if index != pasteStack.items.count - 1 {
            Divider()
              .padding(.vertical, Self.padding)
          }
        }
      }
      .padding(.vertical, Self.padding)
      .readHeight($pasteStackListHeight)
    }
    .frame(maxHeight: pasteStackListHeight)
    .background(background)
    .clipShape(SelectionAppearance.none.rect(cornerRadius: Popup.cornerRadius))
    Spacer()
  }
}
