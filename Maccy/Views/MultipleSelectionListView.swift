import SwiftUI

struct IndexedListItems<Item: Identifiable>: RandomAccessCollection {
  struct Element: Identifiable {
    let index: Int
    let item: Item
    var id: Item.ID { item.id }
  }

  let items: [Item]
  var startIndex: Int { items.startIndex }
  var endIndex: Int { items.endIndex }
  subscript(index: Int) -> Element { Element(index: index, item: items[index]) }
}

struct MultipleSelectionListView<Element, ID, Content>: View
    where ID: Hashable, Content: View, ID == Element.ID, Element: Identifiable {
  var items: [Element]
  var content: (Element?, Element, Element?, Int) -> Content

  var body: some View {
    LazyVStack(spacing: 0) {
      ForEach(IndexedListItems(items: items)) { indexed in
        let index = indexed.index
        let element = indexed.item
        let previous = index > 0 ? items[index - 1] : nil
        let next = index < items.count - 1 ? items[index + 1] : nil
        content(previous, element, next, index)
      }
    }
  }
}
