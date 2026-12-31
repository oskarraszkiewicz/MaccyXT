import SwiftUI

/// Size the actual buttons, not just their surrounding frames. The widest
/// localized title sets the width for the row, including disabled buttons.
struct ActionButtonRow: Layout {
  private let spacing = SettingsSpacing.action

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let width = max(80, sizes.map(\.width).max() ?? 0)
    return CGSize(
      width: width * CGFloat(sizes.count) + spacing * CGFloat(max(0, sizes.count - 1)),
      height: sizes.map(\.height).max() ?? 0
    )
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard !subviews.isEmpty else { return }
    let stride = (bounds.width + spacing) / CGFloat(subviews.count)
    for (index, subview) in subviews.enumerated() {
      subview.place(
        at: CGPoint(x: bounds.minX + CGFloat(index) * stride, y: bounds.midY),
        anchor: .leading,
        proposal: ProposedViewSize(width: stride - spacing, height: bounds.height)
      )
    }
  }
}

struct DialogActions: View {
  let primary: LocalizedStringKey
  var canSubmit = true
  var onCancel: (() -> Void)?
  let onSubmit: () -> Void

  var body: some View {
    ActionButtonRow {
      if let onCancel {
        Button(action: onCancel) { Text("Cancel").frame(maxWidth: .infinity) }
          .keyboardShortcut(.cancelAction)
      }
      Button(action: onSubmit) { Text(primary).frame(maxWidth: .infinity) }
        .keyboardShortcut(.defaultAction)
        .disabled(!canSubmit)
    }
    .controlSize(.regular)
    .frame(maxWidth: .infinity, alignment: .trailing)
  }
}

extension View {
  /// Marks this view as a button that responds to both a mouse tap and VoiceOver activation
  /// (VO-Space) with the same action, so the two input methods never diverge from each other.
  func buttonAction(_ action: @escaping () -> Void) -> some View {
    self
      .accessibilityAddTraits(.isButton)
      .accessibilityAction(.default, action)
      .onTapGesture(perform: action)
  }
}
