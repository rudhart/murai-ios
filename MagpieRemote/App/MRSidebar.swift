import SwiftUI

/// Shortcut values are handled by the existing native navigation stacks.
enum MRShortcut: Hashable {
    case quotas
    case management(ManageArea)
    case connections
}

enum MRMenuItem: Identifiable, Hashable {
    case tab(MRDestination)
    case quotas
    case management(ManageArea)
    case preferences
    case connections

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .tab(let tab): return tab.title
        case .quotas: return "Provider quotas"
        case .management(let area): return LocalizedStringKey(area.title)
        case .preferences: return "Preferences"
        case .connections: return "Server connections"
        }
    }

    var symbol: String {
        switch self {
        case .tab(let tab): return tab.symbol
        case .quotas: return "gauge.with.dots.needle.50percent"
        case .management(let area): return area.icon
        case .preferences: return "slider.horizontal.3"
        case .connections: return "server.rack"
        }
    }

    init(shortcut: MRShortcut) {
        switch shortcut {
        case .quotas: self = .quotas
        case .management(let area): self = .management(area)
        case .connections: self = .connections
        }
    }
}

struct MRMenuSection: Identifiable {
    let title: String
    let items: [MRMenuItem]
    var id: String { title }

    static let all: [Self] = [
        .init(title: String(localized: "Workspace"), items: MRDestination.allCases.map { .tab($0) }),
        .init(title: String(localized: "Pool"), items: [.quotas] + ManageArea.allCases.map { .management($0) }),
        .init(title: String(localized: "Settings"), items: [.preferences, .connections])
    ]
}

/// The same compact connection profile is used in the drawer and iPad sidebar.
/// It goes to the existing saved-server selector; it performs no mutation itself.
struct MRSidebarConnectionLabel: View {
    let host: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            if !dynamicTypeSize.isAccessibilitySize {
                MRSignalMark(edge: 34)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Connection")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(host)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

/// A safe-area-respecting slide-in navigation drawer. Only displayed while open;
/// the underlying workspace remains mounted, but cannot accept touches/focus.
struct MRDrawerPanel: View {
    let active: MRMenuItem
    let host: String
    let choose: (MRMenuItem) -> Void
    let close: () -> Void
    @AccessibilityFocusState private var headerFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 8) {
                Text("Magpie Remote")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($headerFocused)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close navigation menu")
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .padding(.vertical, 6)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(MRMenuSection.all) { section in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(section.title.uppercased())
                                .font(.caption2.weight(.semibold))
                                .tracking(0.8)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 10)
                                .accessibilityLabel(Text(section.title))
                                .accessibilityAddTraits(.isHeader)
                            ForEach(section.items) { item in
                                row(item)
                            }
                        }
                    }
                    // At accessibility sizes the profile can be many lines.
                    // Keep it in the scroll instead of crowding out menu rows.
                    if dynamicTypeSize.isAccessibilitySize {
                        connectionFooter
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            if !dynamicTypeSize.isAccessibilitySize {
                connectionFooter
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The parent paints one continuous opaque gradient across the full
        // window; a separate panel fill would create a visible vertical seam.
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { close() }
        .task {
            // Wait for the mounted accessibility tree rather than forcing
            // focus into a remote/hidden view during presentation.
            await Task.yield()
            if !Task.isCancelled { headerFocused = true }
        }
        // A simultaneous gesture leaves vertical scrolling and row taps intact.
        .simultaneousGesture(
            DragGesture(minimumDistance: 24).onEnded { value in
                let dx = value.translation.width, dy = value.translation.height
                if dx < -64, abs(dx) > 1.35 * abs(dy) { close() }
            }
        )
    }

    private var connectionFooter: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
            Button {
                choose(.connections)
            } label: {
                MRSidebarConnectionLabel(host: host)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Server connections, \(host)")
        }
    }

    private func row(_ item: MRMenuItem) -> some View {
        let selected = active == item
        return Button {
            choose(item)
        } label: {
            HStack(alignment: .center, spacing: 11) {
                Image(systemName: item.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 25)
                    .accessibilityHidden(true)
                Text(item.title)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(selected ? MRTheme.navSelection : Color.clear,
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
