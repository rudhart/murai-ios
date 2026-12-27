import SwiftUI

@main
struct MagpieRemoteApp: App {
    @StateObject private var connection = ConnectionStore()
    @AppStorage("remote.appearance") private var appearance: MRAppearance = .system

    var body: some Scene {
        WindowGroup {
            MRRootShell()
                .environmentObject(connection)
                .preferredColorScheme(appearance.scheme)
                .tint(MRTheme.accent)
        }
    }
}

struct MRRootShell: View {
    @EnvironmentObject private var connection: ConnectionStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("remote.deviceLock") private var lockPreference = false
    @StateObject private var privacy = MRAppPrivacy()
    @State private var showPreferences = false
    @State private var hasUnlockedOnce = false

    private var locked: Bool { privacy.locked || (lockPreference && !privacy.enabled) }
    private var canRestore: Bool { !locked }
    private var canAnimate: Bool { !showPreferences && scenePhase == .active && !locked }

    var body: some View {
        ZStack {
            MRTheme.canvas.ignoresSafeArea()
            if locked && !hasUnlockedOnce {
                // Do not mount sensitive content until the first successful unlock.
                Color.clear
            } else if connection.isRestoring {
                VStack(spacing: 18) {
                    MRSignalMark(edge: 68)
                    ProgressView("Restoring connection…")
                        .font(.subheadline)
                }
            } else if let api = connection.api {
                MRWorkspace(animatesHeader: canAnimate, showPreferences: { if !locked { showPreferences = true } })
                    // Remove stale dashboards and requests when switching hosts.
                    .id(ObjectIdentifier(api))
            } else {
                NavigationStack {
                    ConnectionView()
                        .modifier(MRRootHeader(
                            title: "Connection",
                            animates: canAnimate,
                            showPreferences: { if !locked { showPreferences = true } }
                        ))
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: connection.isRestoring)
        .onAppear {
            if !locked { hasUnlockedOnce = true }
            connection.setForegroundAvailability(active: scenePhase == .active && !locked)
        }
        .task(id: canRestore) {
            if canRestore { await connection.restore() }
        }
        .sheet(isPresented: Binding(
            get: { !locked && showPreferences },
            set: { showPreferences = locked ? false : $0 }
        )) {
            NavigationStack { MRPreferences() }
                .presentationDragIndicator(.visible)
                .magpiePrivacyShield()
        }
        .magpiePrivacyShield()
        .environmentObject(privacy)
        .onChange(of: locked) { _, isLocked in
            if isLocked {
                showPreferences = false
            } else {
                hasUnlockedOnce = true
            }
            connection.setForegroundAvailability(active: scenePhase == .active && !isLocked)
        }
        .onChange(of: lockPreference) { _, enabled in
            privacy.adoptPreference(enabled)
            if locked { showPreferences = false }
            connection.setForegroundAvailability(active: scenePhase == .active && !locked)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                // LAContext itself drives transient .inactive transitions. Only
                // genuine backgrounding relocks and invalidates an auth attempt.
                privacy.background()
                if privacy.locked { showPreferences = false }
            }
            connection.setForegroundAvailability(active: phase == .active && !locked)
        }
    }
}

enum MRDestination: String, CaseIterable, Identifiable {
    case overview, routing, usage, sessions, manage
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .overview: return "Overview"
        case .routing: return "Routing"
        case .usage: return "Usage"
        case .sessions: return "Sessions"
        case .manage: return "Manage"
        }
    }
    var symbol: String {
        switch self {
        case .overview: return "circle.grid.2x2"
        case .routing: return "arrow.triangle.branch"
        case .usage: return "chart.bar.xaxis"
        case .sessions: return "text.bubble"
        case .manage: return "square.stack.3d.up"
        }
    }
    @ViewBuilder var screen: some View {
        switch self {
        case .overview: DashboardView()
        case .routing: RoutingView()
        case .usage: UsageView()
        case .sessions: SessionsView()
        case .manage: ManageView()
        }
    }
}

/// Each tab owns a native stack. Replacing one from the menu invalidates
/// only that stack, not other tabs or their data.
private struct MRStackState {
    let id = UUID()
    var path: [MRShortcut] = []
}

private struct MRWorkspace: View {
    @EnvironmentObject private var connection: ConnectionStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: MRDestination = .overview
    @State private var stacks = Dictionary(uniqueKeysWithValues:
        MRDestination.allCases.map { ($0, MRStackState()) })
    @State private var drawerOpen = false
    // Keep the opaque cover in place until the panel finishes sliding out.
    @State private var drawerCovered = false
    // View-destination NavigationLinks are not always represented in a typed
    // path. Track real root visibility to make reselecting a root reliable.
    @State private var visibleRoots: [MRDestination: UUID] = [:]
    let animatesHeader: Bool
    let showPreferences: () -> Void

    private var activeMenuItem: MRMenuItem {
        if let shortcut = stacks[selected]?.path.last {
            return MRMenuItem(shortcut: shortcut)
        }
        return .tab(selected)
    }

    private var serverHost: String { connection.serverURL?.host ?? "Magpie" }

    var body: some View {
        Group {
            if sizeClass == .regular {
                tabletWorkspace
            } else {
                compactWorkspace
            }
        }
        .onChange(of: sizeClass) { _, newValue in
            if newValue == .regular {
                drawerOpen = false
                drawerCovered = false
            }
        }
    }

    private var tabletWorkspace: some View {
        NavigationSplitView {
            List {
                ForEach(MRMenuSection.all) { section in
                    Section(section.title) {
                        ForEach(section.items) { item in
                            Button { choose(item) } label: {
                                Label(item.title, systemImage: item.symbol)
                                    .foregroundStyle(activeMenuItem == item ? MRTheme.accent : .primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(activeMenuItem == item ? .isSelected : [])
                            .listRowBackground(activeMenuItem == item ? MRTheme.raised : Color.clear)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Magpie Remote")
            .safeAreaInset(edge: .bottom) {
                Button { choose(.connections) } label: {
                    MRSidebarConnectionLabel(host: serverHost)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Server connections, \(serverHost)")
            }
        } detail: {
            destination(selected).id(selected)
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var compactWorkspace: some View {
        ZStack(alignment: .leading) {
            // Keep all five native tab/stack identities. Hide only the system
            // tab bar and expose three quick actions in our safe-area dock.
            TabView(selection: $selected) {
                ForEach(MRDestination.allCases) { item in
                    destination(item)
                        .toolbar(.hidden, for: .tabBar)
                        .tabItem { Label(item.title, systemImage: item.symbol) }
                        .tag(item)
                }
            }
            .toolbar(.hidden, for: .tabBar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MRDock(selected: selected, select: selectDock, showMore: { setDrawer(true) },
                       allowsRoutingHint: isAtRoot(.overview))
            }
            .allowsHitTesting(!drawerCovered)
            .accessibilityHidden(drawerCovered)

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    if drawerCovered {
                        // No tint scrim or blurred snapshot: the entire window,
                        // including the right side, is covered by solid ink.
                        LinearGradient(stops: [
                            .init(color: MRTheme.drawerLeading, location: 0),
                            .init(color: MRTheme.drawerTrailing, location: 0.65),
                            .init(color: MRTheme.drawerTrailing, location: 1)
                        ], startPoint: .leading, endPoint: .trailing)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { setDrawer(false) }
                        .accessibilityHidden(true)
                        .transition(.identity)
                    }

                    if drawerOpen {
                        MRDrawerPanel(active: activeMenuItem, host: serverHost,
                                      choose: choose, close: { setDrawer(false) })
                            .frame(width: dynamicTypeSize.isAccessibilitySize
                                   ? min(440, geometry.size.width * 0.92)
                                   : min(318, geometry.size.width * 0.68))
                            .frame(maxHeight: .infinity, alignment: .top)
                            .transition(.move(edge: .leading))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .allowsHitTesting(drawerCovered)
        }
    }

    private func setDrawer(_ open: Bool) {
        guard sizeClass != .regular, open != drawerOpen else { return }
        if reduceMotion {
            setWithoutAnimation {
                drawerCovered = open
                drawerOpen = open
            }
        } else if open {
            // Make the backdrop fully opaque before sliding the menu in.
            setWithoutAnimation { drawerCovered = true }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                drawerOpen = true
            }
        } else {
            // No underlying content becomes visible through the transparent
            // menu during the exit transition.
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88),
                          completionCriteria: .removed) {
                drawerOpen = false
            } completion: {
                guard !drawerOpen else { return }
                setWithoutAnimation { drawerCovered = false }
            }
        }
    }

    private func setWithoutAnimation(_ update: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, update)
    }

    private func selectDock(_ destination: MRDestination) {
        if selected != destination {
            // Like a native tab selection, recall the other tab's stack.
            selected = destination
        } else if !isAtRoot(destination) {
            // A second tap returns to that tab's actual root.
            navigateTo(destination)
        }
    }

    private func isAtRoot(_ destination: MRDestination) -> Bool {
        guard let stack = stacks[destination], stack.path.isEmpty else { return false }
        return visibleRoots[destination] == stack.id
    }

    private func recordRootVisibility(_ visible: Bool, tab: MRDestination, stackID: UUID) {
        guard stacks[tab]?.id == stackID else { return }
        if visible {
            if visibleRoots[tab] != stackID { visibleRoots[tab] = stackID }
        } else if visibleRoots[tab] == stackID {
            visibleRoots[tab] = nil
        }
    }

    private func choose(_ item: MRMenuItem) {
        setDrawer(false)
        switch item {
        case .tab(let destination):
            // More can open from a detail page. Only skip a reset when the
            // selected tab's actual root is visible (not just an empty path).
            if destination == selected && isAtRoot(destination) { return }
            navigateTo(destination)
        case .quotas:
            navigateTo(.overview, shortcut: .quotas)
        case .management(let area):
            navigateTo(.manage, shortcut: .management(area))
        case .preferences:
            showPreferences()
        case .connections:
            navigateTo(.manage, shortcut: .connections)
        }
    }

    private func navigateTo(_ destination: MRDestination, shortcut: MRShortcut? = nil) {
        // A menu selection is always a direct route, even if the target tab
        // previously had a different detail open. Other tab stacks stay intact.
        visibleRoots[destination] = nil
        stacks[destination] = MRStackState(path: shortcut.map { [$0] } ?? [])
        selected = destination
    }

    private func destination(_ item: MRDestination) -> some View {
        let stack = stacks[item] ?? MRStackState()
        // Ignore an old stack's late path writes during a shortcut selection.
        let path = Binding<[MRShortcut]>(
            get: {
                guard let current = stacks[item], current.id == stack.id else { return stack.path }
                return current.path
            },
            set: { newPath in
                guard stacks[item]?.id == stack.id else { return }
                stacks[item]?.path = newPath
            }
        )
        let showMenu: (() -> Void)? = sizeClass == .regular ? nil : { setDrawer(true) }

        return NavigationStack(path: path) {
            Group {
                if item == .routing {
                    RoutingView(isSelected: item == selected && !drawerCovered && animatesHeader)
                } else {
                    item.screen
                }
            }
            .modifier(MRRootHeader(
                title: item.title,
                animates: animatesHeader && item == selected && !drawerCovered,
                showPreferences: showPreferences,
                showMenu: showMenu,
                rootVisibilityChanged: { visible in
                    recordRootVisibility(visible, tab: item, stackID: stack.id)
                }
            ))
            .toolbar(.hidden, for: .tabBar)
            .navigationDestination(for: MRShortcut.self) { shortcut in
                shortcutScreen(shortcut)
                    .toolbar(.hidden, for: .tabBar)
            }
        }
        .id(stack.id)
    }

    @ViewBuilder private func shortcutScreen(_ shortcut: MRShortcut) -> some View {
        switch shortcut {
        case .quotas:
            PoolQuotaView()
        case .management(let area):
            if let api = connection.api {
                ManageListView(area: area, api: api).id(ObjectIdentifier(api))
            } else {
                ContentUnavailableView("No server connected", systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text("Open Settings and connect to your Magpie host."))
            }
        case .connections:
            ConnectionView()
        }
    }
}
