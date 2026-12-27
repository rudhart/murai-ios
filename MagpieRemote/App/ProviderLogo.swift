import SwiftUI

struct ProviderLogo: View {
    let icon: String?
    var size: CGFloat = 32
    @EnvironmentObject private var connection: ConnectionStore
    @State private var loaded: (source: Source, image: UIImage)?

    private struct Source: Equatable {
        let api: MagpieAPI?
        let icon: String?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.api === rhs.api && lhs.icon == rhs.icon
        }
    }

    var body: some View {
        let source = Source(api: connection.api, icon: icon)
        let tile = RoundedRectangle(cornerRadius: size / 4, style: .continuous)
        ZStack {
            if let loaded, loaded.source == source {
                Image(uiImage: loaded.image).renderingMode(.original).resizable().scaledToFit()
                    .padding(size / 8)
            } else {
                Image(systemName: "cube").font(.system(size: size / 2)).foregroundStyle(Color.gray)
            }
        }
        .frame(width: size, height: size)
        .background(Color.white, in: tile)
        .overlay { tile.strokeBorder(MRTheme.hairline, lineWidth: 1) }
        .accessibilityHidden(true)
        .task(id: source) {
            let image = await source.api?.providerLogo(source.icon)
            guard !Task.isCancelled else { return }
            loaded = image.map { (source, $0) }
        }
    }
}

struct ProviderLabel<Content: View>: View {
    let icon: String?
    var size: CGFloat = 32
    var showLogo = true
    @ViewBuilder let content: () -> Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if showLogo {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: size / 3))
            layout {
                ProviderLogo(icon: icon, size: size)
                content().fixedSize(horizontal: false, vertical: true)
            }
        } else { content() }
    }
}
