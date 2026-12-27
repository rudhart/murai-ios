import SwiftUI
import UIKit

private enum RoutingSegment: String, CaseIterable, Identifiable {
    case live, groups
    var id: Self { self }
    var title: LocalizedStringKey { self == .live ? "Latest" : "Groups" }
}
enum RoutingFeedStatus: Equatable {
    case loading, live, offline, stale, unsupported, unavailable
    var title: String {
        switch self {
        case .loading: return String(localized: "Connecting…")
        case .live: return String(localized: "Connected")
        case .offline: return String(localized: "Gateway is off")
        case .stale: return String(localized: "Data is out of date")
        case .unsupported: return String(localized: "This server doesn’t support this yet.")
        case .unavailable: return String(localized: "Couldn’t read routes. Pull to try again.")
        }
    }
}

/// Retains just normalized snapshots; does not cache trace data to disk.
/// Running state is tied to the selected tab, scene and view lifecycle.
@MainActor
private final class RoutingStore: ObservableObject {
    @Published private(set) var snapshot: RoutingSnapshot?
    @Published private(set) var topology: RoutingTopology?
    @Published private(set) var feed: RoutingFeedStatus = .loading
    @Published private(set) var groupsProblem = false
    @Published private(set) var lastTrace: Date?
    @Published private(set) var lastGroups: Date?
    @Published private(set) var loadingGroups = false
    private var traceTicket = UUID()
    private var groupsTicket = UUID()
    private var failedReads = 0

    func refreshTrace(_ api: MagpieAPI) async {
        let ticket = UUID(); traceTicket = ticket
        do {
            let result = try await RoutingSnapshot.load(api)
            guard !Task.isCancelled, ticket == traceTicket else { return }
            if !result.available {
                // A reachable Web UI is not necessarily a serving gateway.
                snapshot = nil; feed = .offline; lastTrace = Date()
            } else {
                snapshot = result; lastTrace = Date(); feed = .live
            }
            failedReads = 0
        } catch {
            guard !Task.isCancelled, ticket == traceTicket else { return }
            failedReads = min(3,failedReads+1)
            if case .http(let code, _)? = error as? MagpieAPIError, code == 404 || code == 405 {
                snapshot = nil; feed = .unsupported
            } else {
                // There is nothing to mark stale until a readable trace has
                // been received. Never present a first failure as idle.
                feed = snapshot == nil ? .unavailable : .stale
            }
        }
    }
    func refreshGroups(_ api: MagpieAPI) async {
        let ticket = UUID(); groupsTicket = ticket; loadingGroups = true
        defer { if ticket == groupsTicket { loadingGroups = false } }
        do {
            let result = try await RoutingTopology.load(api)
            guard !Task.isCancelled, ticket == groupsTicket else { return }
            topology = result; lastGroups = Date(); groupsProblem = false
        } catch {
            guard !Task.isCancelled, ticket == groupsTicket else { return }
            groupsProblem = true
        }
    }
    func poll(_ api: MagpieAPI, segment: RoutingSegment) async {
        if segment == .groups {
            while !Task.isCancelled {
                await refreshGroups(api)
                do { try await Task.sleep(for:.seconds(30)) } catch { return }
            }
        } else {
            while !Task.isCancelled {
                await refreshTrace(api)
                // Full retained trace, not requests to request-content APIs.
                // Poll gently, backing off failures without replaying writes.
                do { try await Task.sleep(for:.seconds(failedReads == 0 ? 4 : min(20,8*failedReads))) } catch { return }
            }
        }
    }
    func expireTrace() {
        if feed == .live, let lastTrace, Date().timeIntervalSince(lastTrace) > 12 {
            feed = .stale
        }
    }
    func pause() {
        if feed == .live { feed = .stale }
    }
}

struct RoutingView: View {
    @EnvironmentObject private var connection: ConnectionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: RoutingDecision?
    @StateObject private var store = RoutingStore()
    @State private var segment = RoutingSegment.live
    @State private var appeared = false
    @State private var showCount = 12
    var isSelected = true

    private var polling: Bool { appeared && isSelected && scenePhase == .active }
    private var taskKey: String { "\(connection.api.map { ObjectIdentifier($0).debugDescription } ?? "none")/\(polling)/\(segment.rawValue)" }
    private var fresh: Bool { polling && store.feed == .live && segment == .live }

    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                Picker("Request routes",selection:$segment) {
                    ForEach(RoutingSegment.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                if connection.api == nil {
                    ContentUnavailableView("No server connected",systemImage:"antenna.radiowaves.left.and.right",
                                           description:Text("Connect to Magpie in Settings."))
                } else if segment == .live {
                    liveFeed
                } else { groupFeed }
            }.padding(.horizontal,16).padding(.bottom,24).frame(maxWidth:760)
            .frame(maxWidth:.infinity)
        }
        .background(MRTheme.canvas).navigationTitle("Request routes")
        .privacySensitive()
        .sheet(item:$selection) { selected in
            let current = store.snapshot?.routes.first { $0.id == selected.id }
            RoutingDetail(route:current ?? selected,feed:current == nil && fresh ? .stale : feed)
                .magpiePrivacyShield()
        }
        .onAppear { appeared = true }
        .onDisappear { appeared = false; store.pause() }
        .onChange(of:polling) { _, active in if !active { store.pause() } }
        .onChange(of:segment) { _, _ in showCount = 12; store.pause() }
        .task(id:taskKey) {
            guard polling, let api = connection.api else { return }
            if segment == .live { store.pause() }
            await store.poll(api,segment:segment)
        }
        .task(id:polling && segment == .live) {
            guard polling, segment == .live else { return }
            while !Task.isCancelled {
                store.expireTrace()
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
            }
        }
        .refreshable {
            guard polling, let api = connection.api else { return }
            if segment == .live { await store.refreshTrace(api) }
            else { await store.refreshGroups(api) }
        }
    }

    private var feed: RoutingFeedStatus { store.feed == .live && !fresh ? .stale : store.feed }

    @ViewBuilder private var liveFeed: some View {
        let snapshot = store.snapshot
        let featured = snapshot?.featured
        if let routes = snapshot?.routes, !routes.isEmpty {
            RoutingFlowCard(flow:RoutingFlow(routes),fresh:fresh)
        }
        RoutingCard(route:featured,feed:feed,omitted:snapshot?.omittedRoutes ?? 0,lastRead:store.lastTrace)
            .id(featured?.id)
        if let totals = snapshot?.totals {
            let values = [totals.requests.map { String(localized: "\($0.formatted()) requests") },
                          totals.rerouted.map { String(localized: "\($0.formatted()) rerouted") },
                          totals.errors.map { String(localized: "\($0.formatted()) errors") }]
            Text(values.compactMap { $0 }.joined(separator:"  ·  "))
                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                .frame(maxWidth:.infinity)
        }
        if let snapshot, snapshot.routes.count > 1 {
            Text("History").font(.headline).accessibilityAddTraits(.isHeader)
            let others = snapshot.routes.lazy.filter { $0.id != featured?.id }
            ForEach(Array(others.prefix(showCount))) { route in
                Button { selection = route } label: {
                    RoutingHistoryRow(route:route,fresh:fresh)
                }.buttonStyle(.plain).accessibilityHint("Open request details")
            }
            if snapshot.routes.count - 1 > showCount {
                Button("Show more history") { showCount += 12 }
                    .buttonStyle(.bordered).frame(maxWidth:.infinity,minHeight:44)
            }
        }
    }

    @ViewBuilder private var groupFeed: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("GROUP SETTINGS").font(.caption2.weight(.bold)).tracking(1.4).foregroundStyle(MRTheme.accent)
            Text("Available routes").font(.title3.weight(.semibold))
            Text("See each group’s member order, who is ready, and its manual pick.")
                .font(.subheadline).foregroundStyle(.secondary)
            if let update = store.lastGroups {
                Text("Last read at \(update.formatted(date:.omitted,time:.standard))").font(.caption2).foregroundStyle(.secondary)
            }
            if store.groupsProblem {
                Label(store.topology == nil ? "Couldn’t read groups. Pull to try again." : "Couldn’t refresh groups. Showing the last read.",
                      systemImage:"exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(18).frame(maxWidth:.infinity,alignment:.leading).routingSurface()
        if let groups = store.topology?.groups {
            if groups.isEmpty {
                ContentUnavailableView("No groups yet",systemImage:"arrow.triangle.branch",description:Text("Create or copy a group in Manage."))
            } else {
                ForEach(groups) { group in RoutingTopologyCard(group:group) }
            }
        } else if store.loadingGroups { ProgressView("Reading groups…").frame(maxWidth:.infinity) }
    }
}

enum RoutingColors {
    // Distinct from the mint app accent: the blue highway identifies observed
    // attempts across both light and dark mode.
    static let wire = Color(uiColor:UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red:0.475,green:0.675,blue:1,alpha:1)
            : UIColor(red:0.114,green:0.341,blue:0.718,alpha:1)
    })
}
extension View {
    func routingSurface() -> some View {
        background(MRTheme.surface,in:RoundedRectangle(cornerRadius:20,style:.continuous))
            .overlay { RoundedRectangle(cornerRadius:20,style:.continuous).strokeBorder(MRTheme.hairline,lineWidth:1).allowsHitTesting(false) }
    }
}

private struct GroupBranch: View {
    let last: Bool
    var body: some View {
        Canvas { context,size in
            let middle = size.height/2
            var path = Path()
            path.move(to:CGPoint(x:9,y:0))
            path.addLine(to:CGPoint(x:9,y:last ? middle : size.height))
            context.stroke(path,with:.color(MRTheme.hairline),lineWidth:1.2)
            var branch = Path()
            branch.move(to:CGPoint(x:9,y:max(0,middle-12)))
            branch.addQuadCurve(to:CGPoint(x:21,y:middle),control:CGPoint(x:9,y:middle))
            branch.addLine(to:CGPoint(x:size.width,y:middle))
            context.stroke(branch,with:.color(MRTheme.muted.opacity(0.45)),style:StrokeStyle(lineWidth:1.25,lineCap:.round,dash:[2,5]))
        }
    }
}

private struct RoutingTopologyCard: View {
    let group: RoutingTopologyGroup
    @State private var shown = 3
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            let wide = !typeSize.isAccessibilitySize
            let layout = wide ? AnyLayout(HStackLayout(alignment:.top)) : AnyLayout(VStackLayout(alignment:.leading,spacing:6))
            layout {
                VStack(alignment:.leading,spacing:4) {
                    Text(MRAccounts.text(group.title,hidden:hideAccounts)).font(.headline)
                    Text(routingStrategy(group.strategy)).font(.caption).foregroundStyle(.secondary)
                }
                if wide { Spacer(minLength:5) }
                Text(RoutingReadiness.status(off:group.off,ready:group.ready).title)
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }.padding(.bottom,3)
            let members = Array(group.members.prefix(shown))
            VStack(spacing:0) {
                ForEach(Array(members.enumerated()),id:\.element.id) { index, member in
                    HStack(spacing:0) {
                        VStack(alignment:.leading,spacing:4) {
                            Text("\(member.rank) · \(MRAccounts.text(member.title,hidden:hideAccounts))").font(.subheadline.weight(.semibold))
                            if !member.provider.isEmpty && member.provider != member.title {
                                Text(MRAccounts.text(member.provider,hidden:hideAccounts)).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(member.off ? RoutingReadiness.off.title : member.selected ? String(localized: "Picked manually") : RoutingReadiness.status(off:false,ready:member.ready).title)
                                .font(.caption.weight(.medium)).foregroundStyle(member.selected ? MRTheme.accent : Color.secondary)
                            if let count = member.accounts {
                                Text("\(count.formatted()) active keys or accounts").font(.caption2).foregroundStyle(.secondary)
                            }
                        }.padding(10).frame(maxWidth:.infinity,alignment:.leading).background(MRTheme.raised,in:RoundedRectangle(cornerRadius:12)).padding(.vertical,4)
                    }.padding(.leading,wide ? 40 : 25).background(alignment:.leading) {
                        GroupBranch(last:index == members.count-1).frame(width:wide ? 40 : 25).accessibilityHidden(true)
                    }.fixedSize(horizontal:false,vertical:true).accessibilityElement(children:.combine)
                }
            }
            if members.isEmpty { Text("No members yet").font(.caption).foregroundStyle(.secondary) }
            if group.members.count > shown {
                Button { shown += 8 } label: {
                    Text("Show all members (\(group.members.count))")
                        .font(.caption.weight(.medium)).frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(MRTheme.accent)
            }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).routingSurface()
    }
}

private func duration(_ ms: Int) -> String {
    if ms < 1000 { return "\(ms) ms" }
    let seconds = (Double(ms)/1000).formatted(.number.precision(.fractionLength(0...2)))
    return String(localized: "\(seconds) s")
}

private extension RoutingDecision {
    var metrics: String {
        let values = [ms.map(duration),tokens.map { String(localized: "\($0.formatted()) tokens") },cost.map {
            $0.formatted(.currency(code:"USD").precision(.fractionLength(2...6)))
        }]
        return values.compactMap { $0 }.joined(separator:" · ")
    }

    func statusText(fresh: Bool) -> String {
        if !finished && !fresh { return String(localized: "Last seen in progress") }
        return phase == .finished && (answer != nil || outcomes.last?.state == .answered) ? String(localized: "Answered") : phase.title
    }

    var symbol: String {
        switch phase {
        case .active: return "arrow.right.circle"
        case .routing: return "ellipsis.circle"
        case .finished: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .canceled: return "xmark.circle"
        }
    }
}

private struct RoutingHistoryRow: View {
    let route: RoutingDecision
    let fresh: Bool
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let title = route.title + (route.answer.map { " → " + $0 } ?? "")
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:8))
        HStack {
            VStack(alignment:.leading,spacing:5) {
                Text(MRAccounts.text(title,hidden:hideAccounts)).font(.subheadline.weight(.medium))
                layout {
                    let times = [route.start.map { $0.formatted(date:.omitted,time:.standard) },route.ms.map(duration)]
                    let time = times.compactMap { $0 }.joined(separator:" · ")
                    if !time.isEmpty { Text(time).monospacedDigit() }
                    if route.phase != .finished {
                        Label(route.statusText(fresh:fresh),systemImage:route.symbol)
                            .foregroundStyle(route.phase == .failed ? Color.red : Color.primary)
                    }
                    if route.rerouted {
                        Label("Rerouted",systemImage:"arrow.triangle.branch").foregroundStyle(RoutingColors.wire)
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:2)
            Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
        }.padding(.horizontal,14).padding(.vertical,10).frame(minHeight:44)
            .routingSurface().contentShape(Rectangle()).accessibilityElement(children:.combine)
    }
}

struct RoutingDetail: View {
    let route: RoutingDecision
    let feed: RoutingFeedStatus
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                RoutingCard(route:route,feed:feed,detail:true)
                    .padding(16).frame(maxWidth:760).frame(maxWidth:.infinity)
            }.background(MRTheme.canvas).navigationTitle("Request details")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Close") { dismiss() } } }
        }.privacySensitive()
    }
}

private struct RoutingCard: View {
    let route: RoutingDecision?
    let feed: RoutingFeedStatus
    var omitted = 0
    var lastRead: Date?
    var detail = false
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var fresh: Bool { feed == .live }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            header
            if omitted > 0 {
                Label("\(omitted) requests can’t be shown.",systemImage:"exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let route {
                RoutingPath(route:route,fresh:fresh,hidden:hideAccounts)
                result(route)
                if detail {
                    attempts(route)
                    let candidates = route.seats.filter { $0.rank != nil }
                    if !candidates.isEmpty {
                        sectionTitle("Provider choices")
                        ForEach(candidates) { candidate($0) }
                    }
                } else {
                    let unused = route.unused
                    if !unused.isEmpty {
                        Divider()
                        DisclosureGroup {
                            ForEach(unused) { candidate($0) }
                        } label: {
                            Text(route.finished ? "\(unused.count) backups not used" : "\(unused.count) backups not used yet")
                                .font(.subheadline.weight(.medium)).frame(minHeight:44)
                        }.tint(MRTheme.accent)
                    }
                }
            } else if fresh || feed == .stale {
                Text(fresh ? "No requests yet." : "No requests in the last read.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }.padding(.horizontal,16).padding(.vertical,8)
            .frame(maxWidth:.infinity,alignment:.leading).routingSurface()
    }

    @ViewBuilder private var header: some View {
        let stacked = typeSize.isAccessibilitySize || feed == .unsupported || feed == .unavailable
        let layout = stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:2)) : AnyLayout(HStackLayout(spacing:6))
        layout {
            HStack(spacing:6) {
                if feed == .loading { ProgressView().controlSize(.small).accessibilityHidden(true) }
                else {
                    Image(systemName:fresh ? "waveform.path.ecg" : "exclamationmark.circle").accessibilityHidden(true)
                }
                Text(feed.title)
            }.font(.caption.weight(.semibold)).foregroundStyle(fresh ? MRTheme.accent : Color.secondary)
            if !stacked { Spacer(minLength:0) }
            Button { hideAccounts.toggle() } label: {
                Label(hideAccounts ? "Show accounts" : "Hide accounts",systemImage:hideAccounts ? "eye" : "eye.slash")
                    .font(.caption.weight(.medium)).frame(minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(MRTheme.accent)
        }
        if feed == .stale, let lastRead {
            Text("Last read at \(lastRead.formatted(date:.omitted,time:.standard)).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func result(_ route: RoutingDecision) -> some View {
        let group = route.title + (route.strategy.map { " · " + routingStrategy($0) } ?? "")
        let last = route.outcomes.last
        let model = route.answer ?? last?.model
        let target = [last?.provider,model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:" · ")
        VStack(alignment:.leading,spacing:5) {
            Text(MRAccounts.text(group,hidden:hideAccounts)).font(.subheadline).foregroundStyle(.secondary)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout())
            layout {
                Label(route.statusText(fresh:fresh),systemImage:route.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(route.phase == .failed ? Color.red : MRTheme.accent)
                if let code = route.status, detail || route.phase == .failed {
                    Text("HTTP \(String(code))").font(.caption).foregroundStyle(.secondary)
                }
                if let start = route.start {
                    if !typeSize.isAccessibilitySize { Spacer(minLength:0) }
                    Text(start.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !target.isEmpty { Text(MRAccounts.text(target,hidden:hideAccounts)).font(.headline) }
            let metrics = route.metrics
            if !metrics.isEmpty { Text(metrics).font(.subheadline.monospacedDigit()) }
            if detail {
                let extra = [route.ttft.map { String(localized: "First token in \(duration($0))") },route.out.map { String(localized: "\($0.formatted()) output tokens") }]
                if route.ttft != nil || route.out != nil {
                    Text(extra.compactMap { $0 }.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(.vertical,4)
        let failures = route.failures(hidden:hideAccounts)
        if !failures.isEmpty {
            Label(failures,systemImage:"exclamationmark.triangle.fill")
                .font(.footnote.weight(.medium)).padding(10)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(Color.red.opacity(0.09),in:RoundedRectangle(cornerRadius:10))
        }
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.headline).padding(.top,6).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func attempts(_ route: RoutingDecision) -> some View {
        sectionTitle("Attempts in order")
        if route.outcomes.isEmpty { Text("No attempts recorded.").font(.footnote) }
        ForEach(route.outcomes) { attempt in
            let name = MRAccounts.label(attempt.account,hidden:hideAccounts)
            let target = [attempt.provider,attempt.served ?? attempt.model,name].filter { !$0.isEmpty }.joined(separator:" · ")
            let state = attempt.state == .active && !fresh ? String(localized: "Last tried") : attempt.state.title
            let details = [state,attempt.http.map { "HTTP \($0)" },attempt.ms.map(duration)]
            VStack(alignment:.leading,spacing:4) {
                Text("\(attempt.id + 1). \(MRAccounts.text(target,hidden:hideAccounts))").font(.subheadline.weight(.medium))
                Text(details.compactMap { $0 }.joined(separator:" · ")).font(.caption)
                    .foregroundStyle(attempt.state == .failed ? Color.red : Color.secondary)
            }.accessibilityElement(children:.combine)
        }
    }

    private func candidate(_ seat: RoutingSeat) -> some View {
        let name = MRAccounts.label(seat.account,hidden:hideAccounts)
        let rank = seat.rank.map { "#\($0)" } ?? ""
        let top = [rank,seat.label,seat.model].filter { !$0.isEmpty }.joined(separator:" · ")
        let quota = seat.quota.map { String(localized: "\($0.formatted(.percent.precision(.fractionLength(0)))) left") } ?? String(localized: "Quota unknown")
        let state = !fresh && seat.status == .active ? String(localized: "Last tried") : seat.status.title
        let bottom = [name,seat.plan,quota,detail ? state : ""].filter { !$0.isEmpty }.joined(separator:" · ")
        return VStack(alignment:.leading,spacing:3) {
            Text(MRAccounts.text(top,hidden:hideAccounts)).font(.footnote.weight(.medium))
            Text(MRAccounts.text(bottom,hidden:hideAccounts)).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4).accessibilityElement(children:.combine)
    }
}

private struct RoutingPath: View {
    let route: RoutingDecision
    let fresh: Bool
    let hidden: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    private var vertical: Bool { typeSize.isAccessibilitySize }
    private var last: RoutingAttemptOutcome? { route.outcomes.last }
    private var destination: String {
        if let last { return last.destination(hidden:hidden) }
        if let answer = route.answer { return MRAccounts.text(answer,hidden:hidden) }
        return route.finished ? String(localized: "Not recorded") : String(localized: "Choosing a provider")
    }
    private var client: String { MRAccounts.text(route.client,hidden:hidden) }
    private var destinationIcon: String {
        switch last?.state {
        case .failed: return "exclamationmark.triangle.fill"
        case .canceled: return "xmark"
        case .answered: return "checkmark"
        case .active: return "arrow.up.right"
        default: return "ellipsis"
        }
    }

    var body: some View {
        let moving = fresh && route.phase == .active
        let used = last != nil || route.answer != nil
        let layout = vertical ? AnyLayout(VStackLayout(alignment:.leading,spacing:0)) : AnyLayout(HStackLayout(alignment:.top,spacing:0))
        layout {
            node(client,icon:"desktopcomputer",used:true)
            if vertical { connector(used:true,moving:moving) }
            node("Magpie",icon:nil,used:true)
            if vertical { connector(used:used,moving:moving) }
            node(destination,icon:destinationIcon,used:used)
        }.background(alignment:.top) {
            if !vertical {
                GeometryReader { proxy in
                    let step = proxy.size.width/3
                    HStack(spacing:44) {
                        RoutingWire(used:true,moving:moving)
                        RoutingWire(used:used,moving:moving)
                    }.padding(.horizontal,step/2 + 22)
                }.frame(height:36)
            }
        }.accessibilityElement(children:.ignore)
            .accessibilityLabel("From \(client) through Magpie. Last destination, \(destination).")
    }

    private func node(_ title: String, icon: String?, used: Bool) -> some View {
        let layout = vertical ? AnyLayout(HStackLayout(spacing:10)) : AnyLayout(VStackLayout(spacing:6))
        return layout {
            ZStack {
                Circle().fill(MRTheme.raised)
                if let icon {
                    Image(systemName:icon).font(.system(size:16,weight:.semibold))
                        .foregroundStyle(used ? RoutingColors.wire : Color.secondary)
                } else { MRSignalMark(edge:26) }
            }.frame(width:36,height:36)
            Text(title).font(.caption.weight(.semibold)).multilineTextAlignment(vertical ? .leading : .center)
                .lineLimit(vertical ? nil : 2).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:vertical ? .leading : .center)
    }

    private func connector(used: Bool, moving: Bool) -> some View {
        RoutingWire(used:used,moving:moving,vertical:true).frame(width:36,height:24)
    }
}

/// Only the observed path moves, and only while the request is live.
private struct RoutingWire: View {
    let used: Bool
    let moving: Bool
    var vertical = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var visible = false

    var body: some View {
        Group {
            if moving && used && visible && !reduceMotion && phase == .active {
                TimelineView(.animation(minimumInterval:1.0/20.0)) { tick in
                    drawing(offset:-(tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:0.7)/0.7)*8)
                }
            } else { drawing(offset:0) }
        }.onAppear { visible = true }.onDisappear { visible = false }
    }

    private func drawing(offset: Double) -> some View {
        Canvas { context,size in
            let length = (vertical ? size.height : size.width) - 3
            let tint = used ? RoutingColors.wire : MRTheme.hairline
            func point(_ along: CGFloat, _ across: CGFloat = 0) -> CGPoint {
                vertical ? CGPoint(x:size.width/2+across,y:along) : CGPoint(x:along,y:size.height/2+across)
            }
            var line = Path()
            line.move(to:point(2))
            line.addLine(to:point(length))
            context.stroke(line,with:.color(tint),style:StrokeStyle(lineWidth:2,lineCap:.round,
                           dash:moving || !used ? [3,5] : [],dashPhase:CGFloat(offset)))
            var arrow = Path()
            arrow.move(to:point(length-5,-4))
            arrow.addLine(to:point(length))
            arrow.addLine(to:point(length-5,4))
            context.stroke(arrow,with:.color(tint),style:StrokeStyle(lineWidth:2,lineCap:.round,lineJoin:.round))
        }
    }
}
