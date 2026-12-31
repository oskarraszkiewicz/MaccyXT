import SwiftUI

enum SettingsSpacing {
    static let inset: CGFloat = 20
    static let group: CGFloat = 12
    static let field: CGFloat = 10
    static let action: CGFloat = 8
}

struct SettingsHeading: View {
    enum Style {
        case title
        case section

        var font: Font {
            switch self {
            case .title: .title2.weight(.semibold)
            case .section: .headline
            }
        }
    }

    let title: Text
    let style: Style

    init(_ title: Text, style: Style = .title) {
        self.title = title
        self.style = style
    }

    var body: some View {
        title.font(style.font).accessibilityAddTraits(.isHeader)
    }
}

struct SettingsSheet<Content: View, Footer: View>: View {
    let title: Text
    let detail: Text?
    let width: CGFloat
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    init(title: Text, detail: Text? = nil, width: CGFloat,
         @ViewBuilder content: @escaping () -> Content, @ViewBuilder footer: @escaping () -> Footer) {
        self.title = title
        self.detail = detail
        self.width = width
        self.content = content
        self.footer = footer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                SettingsHeading(title)
                if let detail {
                    detail.font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, SettingsSpacing.inset)
            .padding(.vertical, 16)
            Divider()
            VStack(alignment: .leading, spacing: SettingsSpacing.field, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SettingsSpacing.inset)
                .padding(.vertical, 14)
            Divider()
            VStack(alignment: .leading, spacing: SettingsSpacing.action, content: footer)
                .padding(.horizontal, SettingsSpacing.inset)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: width)
    }
}
