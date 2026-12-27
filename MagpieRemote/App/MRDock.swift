import SwiftUI

/// Three quick actions, leaving the full workspace menu in the sidebar.
/// The bird is the neutral official mask, not a second animation timeline.
struct MRDock: View {
    let selected: MRDestination
    let select: (MRDestination) -> Void
    let showMore: () -> Void
    var allowsRoutingHint = true
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage("remote.routingHintSeen") private var routingHintSeen = false

    private var height: CGFloat { verticalSizeClass == .compact ? 44 : 48 }
    private var moreActive: Bool { selected != .overview && selected != .routing }

    var body: some View {
        VStack(spacing: 0) {
            // A first-use explanation is optional, nonmodal, and dismissible.
            // Never label the individual dock icons or automatically navigate.
            if allowsRoutingHint && !routingHintSeen && selected == .overview && verticalSizeClass != .compact {
                routingHint
            }

            HStack(alignment: .center, spacing: 8) {
                dockButton("Overview", active: selected == .overview,
                           action: { select(.overview) }) {
                    Image(systemName: "house")
                        .font(.system(size: 24, weight: .regular))
                }
                dockButton("Routing", active: selected == .routing,
                           action: openRouting) {
                    Image("MagpieLogoMotion12")
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                }
                .accessibilityHint("View live gateway decisions and fallback")
                dockButton("More", active: moreActive, representsSelection: false,
                           action: showMore) {
                    VStack(alignment: .center, spacing: 3) {
                        HStack(alignment: .center, spacing: 3) { dot; dot }
                        HStack(alignment: .center, spacing: 3) { dot; dot }
                    }
                }
                // More opens a menu, it is not itself a selected destination.
                // The visual pill still identifies the current extra section.
                .accessibilityValue(moreActive ? Text("Current section: ") + Text(selected.title) : Text(""))
                .accessibilityHint("Open navigation menu")
            }
            .frame(maxWidth: 280, alignment: .center)
            .padding(.horizontal, 12)
            .padding(.vertical, verticalSizeClass == .compact ? 4 : 6)
        }
        .frame(maxWidth: .infinity)
        .background(MRTheme.dockBase.ignoresSafeArea(edges: .bottom))
        .onAppear {
            if !routingHintSeen && selected == .routing { routingHintSeen = true }
        }
        .onChange(of: selected) { _, destination in
            if !routingHintSeen && destination == .routing { routingHintSeen = true }
        }
    }

    private var routingHint: some View {
        HStack(alignment: .center, spacing: 4) {
            Button(action: openRouting) {
                HStack(alignment: .center, spacing: 7) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 15, weight: .medium))
                        .accessibilityHidden(true)
                    Text("The bird opens live Routing.")
                        .font(.caption.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open live Routing")
            .accessibilityHint("The center Magpie icon opens Routing")
            Button { routingHintSeen = true } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Routing tip")
        }
        .foregroundStyle(MRTheme.dockInactive)
        .padding(.leading, 12)
        .frame(maxWidth: 340)
        .background(MRTheme.navSelection, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func openRouting() {
        routingHintSeen = true
        select(.routing)
    }

    private var dot: some View {
        Circle()
            .strokeBorder(.foreground, lineWidth: 1.5)
            .frame(width: 9, height: 9)
    }

    private func dockButton<Icon: View>(
        _ label: LocalizedStringKey, active: Bool,
        representsSelection: Bool = true, action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            icon()
                .foregroundStyle(active ? Color.primary : MRTheme.dockInactive)
                .accessibilityHidden(true)
                // Center every glyph (SF Symbol, raster logo, and custom
                // circles) in the same box; identical flexible hit slots
                // divide the dock's width evenly on narrow screens too.
                .frame(width: 32, height: 32, alignment: .center)
                .frame(minWidth: 44, maxWidth: .infinity, alignment: .center)
                .frame(height: height, alignment: .center)
                .background(active ? MRTheme.navSelection : Color.clear, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(active && representsSelection ? .isSelected : [])
    }
}
