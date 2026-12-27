import SwiftUI

/// Decorative Magpie logo. A local timeline updates only this icon,
/// never the workspace, connection store, or its surrounding navigation bar.
struct MagpieAvatar: View {
    let edge: CGFloat
    var animates = true

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    private var canAnimate: Bool {
        animates && visible && scenePhase == .active && !reduceMotion
    }

    var body: some View {
        Group {
            if canAnimate {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                    if context.cadence == .live {
                        let pose = Pose(at: context.date)
                        artwork(pose.frame)
                            .scaleEffect(pose.scale)
                            .rotationEffect(.degrees(pose.tilt))
                            .offset(y: pose.bob)
                    } else {
                        artwork(Self.neutralFrame)
                    }
                }
            } else {
                artwork(Self.neutralFrame)
            }
        }
        .frame(width: edge, height: edge)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }

    private static let neutralFrame = 12
    private static let frameNames = (0...24).map { index in
        "MagpieLogoMotion" + (index < 10 ? "0" : "") + String(index)
    }

    private func artwork(_ frame: Int) -> some View {
        Image(Self.frameNames[frame])
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            // Template masks preserve the original silhouette while adapting
            // the logo’s ink to both appearances. Their padding fits the motion.
            .foregroundStyle(Color.primary)
            .frame(width: edge, height: edge)
    }

    /// A 4.8-second float, with two gentle tail sways per cycle.
    /// A shared wall-clock phase avoids retaining an invisible timer.
    private struct Pose {
        let frame: Int
        let scale: CGFloat
        let tilt: Double
        let bob: CGFloat

        init(at date: Date) {
            let elapsed = date.timeIntervalSinceReferenceDate
            let phase = elapsed.truncatingRemainder(dividingBy: 4.8) * (2 * Double.pi / 4.8)
            let wave = sin(phase)
            frame = max(0, min(24, Int((12 + 12 * sin(phase * 2)).rounded())))
            scale = CGFloat(1 + 0.018 * wave)
            bob = CGFloat(-0.9 * wave)
            tilt = 1.8 * cos(phase)
        }
    }
}

/// An inline native toolbar keeps the mascot centered without replacing or
/// hiding the section label. Detail screens retain their own navigation title.
struct MRRootHeader: ViewModifier {
    let title: LocalizedStringKey
    let animates: Bool
    let showPreferences: () -> Void
    var showMenu: (() -> Void)? = nil
    var rootVisibilityChanged: ((Bool) -> Void)? = nil
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var requestedBadgeFont: CGFloat = 11
    @State private var rootVisible = true

    // Preserve the approved logo + capsule at ordinary sizes, scale the
    // decorative badge as the native bar allows, and give large screen titles
    // their own unlimited-width content header rather than squeezing them.
    private var toolbarHeight: CGFloat { verticalSizeClass == .compact ? 32 : 44 }
    private var badgeFont: CGFloat {
        min(max(11, requestedBadgeFont), verticalSizeClass == .compact ? 12 : 15)
    }
    private var badgeHeight: CGFloat { max(14, (badgeFont * 1.25).rounded(.up)) }
    private var avatarEdge: CGFloat { toolbarHeight - badgeHeight }
    private var titleInContent: Bool {
        dynamicTypeSize >= .xxLarge ||
        ((showMenu != nil || verticalSizeClass == .compact) && dynamicTypeSize >= .xLarge)
    }

    func body(content: Content) -> some View {
        rootWithMenuGesture(content)
            .safeAreaInset(edge: .top, spacing: 0) {
                if titleInContent {
                    Text(title)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(MRTheme.canvas)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                rootVisible = true
                rootVisibilityChanged?(true)
            }
            .onDisappear {
                rootVisible = false
                rootVisibilityChanged?(false)
            }
            .toolbar {
                if rootVisible {
                    ToolbarItem(placement: .topBarLeading) {
                        HStack(spacing: 2) {
                            if let showMenu {
                                Button(action: showMenu) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Capsule().frame(width: 22, height: 1.8)
                                        Capsule().frame(width: 15, height: 1.8)
                                    }
                                    .foregroundStyle(Color.primary)
                                    .frame(width: 44, height: toolbarHeight)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Open navigation menu")
                            }
                            if !titleInContent {
                                Text(title)
                                    .font(showMenu == nil ? .headline : .subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.9)
                                    .frame(maxWidth: showMenu == nil ? nil : 68, alignment: .leading)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            MagpieAvatar(edge: avatarEdge, animates: animates)
                            Text("Magpie")
                                .font(.system(size: badgeFont, weight: .semibold))
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7)
                                .frame(height: badgeHeight)
                                .background(MRTheme.raised, in: Capsule())
                        }
                        // Fit the native inline bar without moving the
                        // navigation title, back controls or preferences.
                        .frame(height: toolbarHeight)
                        .accessibilityElement(children: .combine)
                        .allowsHitTesting(false)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: showPreferences) {
                        Image(systemName: "slider.horizontal.3")
                            .frame(width: 44, height: toolbarHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Preferences")
                }
            }
    }

    @ViewBuilder private func rootWithMenuGesture(_ content: Content) -> some View {
        if let showMenu {
            // A simultaneous gesture on the root content does not lay a
            // touch-blocking strip over its list. Detail screens have their
            // own navigation lifecycle and keep the native back gesture.
            content.simultaneousGesture(
                DragGesture(minimumDistance: 24, coordinateSpace: .local).onEnded { value in
                    let dx = value.translation.width, dy = value.translation.height
                    guard rootVisible, value.startLocation.x <= 24,
                          dx >= 72, abs(dx) > 1.35 * abs(dy) else { return }
                    showMenu()
                }
            )
        } else {
            content
        }
    }
}
