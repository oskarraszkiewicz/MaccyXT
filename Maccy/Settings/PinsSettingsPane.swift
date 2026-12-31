import SwiftData
import SwiftUI

struct PinPickerView: View {
  @Bindable var item: HistoryItem
  var availablePins: [String]

  var body: some View {
    if let pin = item.pin {
      // Ensure unique pins for ForEach
      let uniquePins = Array(Set(availablePins + [pin])).sorted()
      Picker("", selection: $item.pin) {
        ForEach(uniquePins, id: \.self) { pin in
          Text(pin)
            .tag(pin as String?)
        }
      }
      .controlSize(.small)
      .labelsHidden()
      .accessibilityLabel(Text("Key", tableName: "PinsSettings"))
    }
  }
}

struct PinTitleView: View {
  @Bindable var item: HistoryItem

  var body: some View {
    TextField("", text: $item.title)
      .accessibilityLabel(Text("Alias", tableName: "PinsSettings"))
  }
}

struct PinValueView: View {
  @MainActor
  final class Draft: ObservableObject {
    @Published var value: String
    let isEditable: Bool
    let isRichText: Bool

    init(item: HistoryItem) {
      guard !item.hasImage, item.fileURLs.isEmpty else {
        value = ""
        isEditable = false
        isRichText = false
        return
      }

      let plainText = item.text
      let richText = autoreleasepool { item.rtf?.string }
      if let plainText, !plainText.isEmpty {
        value = plainText
      } else if let richText, !richText.isEmpty {
        value = richText
      } else {
        value = item.title
      }
      isEditable = plainText != nil || richText != nil
      isRichText = richText != nil
    }
  }

  @Bindable var item: HistoryItem
  @StateObject private var draft: Draft
  @FocusState private var isEditing: Bool
  @State private var saveTask: Task<Void, Never>?
  @State private var hasUnsavedChanges = false

  init(item: HistoryItem) {
    self.item = item
    // StateObject's lazy initializer reads the payload once per cell lifetime.
    self._draft = StateObject(wrappedValue: Draft(item: item))
  }

  var body: some View {
    Group {
      if draft.isEditable {
        HStack(spacing: 6) {
          TextField("", text: $draft.value)
            .focused($isEditing)
            .onSubmit {
              updateItemContent()
            }
            .onChange(of: draft.value) { _, _ in
              hasUnsavedChanges = true
              saveTask?.cancel()
              saveTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                updateItemContent()
              }
            }
            .onChange(of: isEditing) { _, editing in
              if !editing { updateItemContent() }
            }
            .onDisappear { updateItemContent() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
              updateItemContent()
            }
            .accessibilityLabel(Text("Content", tableName: "PinsSettings"))

          if draft.isRichText {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .frame(width: 16)
              .help(Text("RichTextEditWarning", tableName: "PinsSettings"))
              .accessibilityLabel(Text("RichTextEditWarning", tableName: "PinsSettings"))
              .opacity(isEditing ? 1 : 0)
              .accessibilityHidden(!isEditing)
          }
        }
      } else {
        // Non-editable display for non-text content
        Text("ContentIsNotText", tableName: "PinsSettings")
          .foregroundStyle(.secondary)
          .italic()
          .lineLimit(1)
      }
    }
  }

  private func updateItemContent() {
    saveTask?.cancel()
    saveTask = nil
    guard hasUnsavedChanges, item.modelContext != nil, !item.isDeleted, draft.isEditable else { return }

    // Remove all non-plain-text content
    let stringType = NSPasteboard.PasteboardType.string.rawValue
    item.contents.removeAll { content in
      guard content.type != stringType else { return false }
      content.scheduleFileRemoval()
      Storage.shared.context.delete(content)
      return true
    }

    // Update or add the plain text content
    if let index = item.contents.firstIndex(where: { $0.type == stringType }) {
      if let data = draft.value.data(using: .utf8) {
        item.contents[index].replaceData(data)
      }
    } else {
      if let data = draft.value.data(using: .utf8) {
        let newContent = HistoryItemContent(type: stringType, value: data)
        item.contents.append(newContent)
      }
    }
    if History.shared.persistContents(of: item) { hasUnsavedChanges = false }
    // Keep the existing title for images and other non-text content.
  }
}

struct PinsSettingsPane: View {
  @Environment(AppState.self) private var appState
  @Environment(\.modelContext) private var modelContext

  @Query(filter: #Predicate<HistoryItem> { $0.pin != nil }, sort: \.firstCopiedAt)
  private var items: [HistoryItem]

  @State private var availablePins: [String] = []
  @State private var selection: PersistentIdentifier?

  var body: some View {
    VStack(alignment: .leading, spacing: PreferencesLayout.listSpacing) {
      Table(items, selection: $selection) {
        TableColumn(Text("Key", tableName: "PinsSettings")) { item in
          PinPickerView(item: item, availablePins: availablePins)
            .onChange(of: item.pin) {
              availablePins = HistoryItem.availablePins(in: items)
            }
        }
        .width(60)

        TableColumn(Text("Alias", tableName: "PinsSettings")) { item in
          PinTitleView(item: item)
        }
        .width(min: 140, ideal: 190)

        TableColumn(Text("Content", tableName: "PinsSettings")) { item in
          PinValueView(item: item)
        }
        .width(min: 210, ideal: 370)
      }
      .tableStyle(.bordered)
      .onAppear {
        availablePins = HistoryItem.availablePins(in: items)
      }
      .onDeleteCommand {
        guard let selection,
              let item = appState.history.items.first(where: { $0.item.id == selection }) else {
          return
        }

        appState.history.delete(item)
      }
    }
    .padding(PreferencesLayout.inset)
    .preferencesViewport(upTo: 440)
  }
}
