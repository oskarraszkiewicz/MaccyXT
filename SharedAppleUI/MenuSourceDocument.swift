import Foundation

/// Version 1 rows embedded in applet documents.
enum MenuSourceDocument {
  static let maximumRows = 40

  enum Row: Equatable, Sendable {
    case link(String, URL, icon: IntegrationIcon? = nil)
    case label(String, icon: IntegrationIcon? = nil)
    case form(MenuSourceForm, icon: IntegrationIcon? = nil)
    case button(String, actionID: String, icon: IntegrationIcon? = nil)
    case separator
  }

  static func validated(_ items: [WireRow],
                        isValidTitle: (String) -> Bool, webURL: (String) -> URL?) -> [Row]? {
    guard items.count <= maximumRows else { return nil }
    var rows: [Row] = []
    rows.reserveCapacity(items.count)
    for row in items {
      switch row {
      case .link(let title, let address, let icon):
        guard isValidTitle(title), let url = webURL(address) else { return nil }
        rows.append(.link(title, url, icon: icon))
      case .label(let title, let icon):
        guard isValidTitle(title) else { return nil }
        rows.append(.label(title, icon: icon))
      case .form(let form, let icon):
        rows.append(.form(form, icon: icon))
      case .button(let title, let id, let icon):
        guard isValidTitle(title), IntegrationValues.isValidID(id) else { return nil }
        rows.append(.button(title, actionID: id, icon: icon))
      case .separator:
        rows.append(.separator)
      }
    }
    return rows
  }

  enum WireRow: Decodable {
    case link(String, String, IntegrationIcon?)
    case label(String, IntegrationIcon?)
    case form(MenuSourceForm, IntegrationIcon?)
    case button(String, String, IntegrationIcon?)
    case separator

    private enum CodingKeys: String, CodingKey { case type, title, url, icon, actionID }
    private enum Kind: String, Decodable { case link, label, form, separator, button }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      switch try container.decode(Kind.self, forKey: .type) {
      case .link:
        self = .link(try container.decode(String.self, forKey: .title),
                     try container.decode(String.self, forKey: .url),
                     try? container.decode(IntegrationIcon.self, forKey: .icon))
      case .label:
        self = .label(try container.decode(String.self, forKey: .title),
                      try? container.decode(IntegrationIcon.self, forKey: .icon))
      case .form:
        self = .form(try MenuSourceForm(from: decoder),
                     try? container.decode(IntegrationIcon.self, forKey: .icon))
      case .button:
        self = .button(try container.decode(String.self, forKey: .title),
                       try container.decode(String.self, forKey: .actionID),
                       try? container.decode(IntegrationIcon.self, forKey: .icon))
      case .separator:
        self = .separator
      }
    }
  }
}
