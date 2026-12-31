import SwiftUI

struct SlideoutContentView: View {
  @Environment(AppState.self) var appState
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    VStack {
      ToolbarView()

      if appState.preview.state.isOpen, scenePhase == .active,
         let item = appState.navigator.leadHistoryItem {
        PreviewItemView(item: item)
          .id(item.id)
      } else if let pasteStack = appState.history.pasteStack,
        appState.navigator.pasteStackSelected {
        PasteStackPreviewView(pasteStack: pasteStack)
      } else {
        EmptyView()
      }
    }
    .padding(.horizontal)
    .padding(.bottom)
    .padding(.top, Popup.verticalPadding)
  }

}
