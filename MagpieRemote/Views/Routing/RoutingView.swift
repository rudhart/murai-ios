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
        case .live: return String(localized: "Live")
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

    func refreshTrace(_ api: MagpieAPI, whole: Bool = false) async {
        let ticket = UUID(); traceTicket = ticket
        do {
            // Anything but a live reading starts again from the whole trace.
            let result = try await RoutingSnapshot.load(api,after:feed == .live && !whole ? snapshot : nil)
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
                let asked = feed == .live ? snapshot?.seq : nil
                let start = ContinuousClock.now
                await refreshTrace(api)
                // A server that holds the answer back sets the pace itself. One
                // that replies at once with nothing new is asked gently instead.
                let paced = feed == .live && snapshot?.seq != nil &&
                    (snapshot?.seq != asked || start.duration(to:.now) > .seconds(1))
                let pause = paced ? 0.1 : failedReads == 0 ? 4 : Double(min(20,8*failedReads))
                do { try await Task.sleep(for:.seconds(pause)) } catch { return }
            }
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
    /// Kept here so the list stays open while requests come and go.
    @State private var allDestinations = false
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
        .refreshable {
            guard polling, let api = connection.api else { return }
            if segment == .live { await store.refreshTrace(api,whole:true) }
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
        RoutingCard(route:featured,feed:feed,omitted:snapshot?.omittedRoutes ?? 0,lastRead:store.lastTrace,all:$allDestinations)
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
    static let reply = Color(uiColor:UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red:1,green:0.43,blue:0.45,alpha:1)
            : UIColor(red:0.82,green:0.12,blue:0.18,alpha:1)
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
        return answered ? String(localized: "Answered") : phase.title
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
        let target = route.target
        let title = route.client + " → " + (target.isEmpty ? route.title : target)
        let notes = (route.origins + (target.isEmpty ? [] : [route.title])).joined(separator:" · ")
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:8))
        HStack {
            VStack(alignment:.leading,spacing:5) {
                Text(MRAccounts.text(title,hidden:hideAccounts)).font(.subheadline.weight(.medium))
                if !notes.isEmpty { Text(MRAccounts.text(notes,hidden:hideAccounts)).font(.caption).foregroundStyle(.secondary) }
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
    var all: Binding<Bool> = .constant(false)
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
                RoutingPath(route:route,fresh:fresh,hidden:hideAccounts,all:all.wrappedValue)
                let places = route.destinations(all:true).count
                if !detail && places > route.destinations(all:false).count {
                    Button { all.wrappedValue.toggle() } label: {
                        Text(all.wrappedValue ? "Show fewer destinations" : "Show all \(places) destinations")
                            .font(.caption.weight(.medium)).frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(MRTheme.accent)
                }
                result(route)
                if detail {
                    attempts(route)
                    let candidates = route.seats.filter { $0.rank != nil }
                    if !candidates.isEmpty {
                        sectionTitle("Provider choices")
                        ForEach(candidates) { candidate($0) }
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
        let target = route.target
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
            if let reason = route.reasonText(hidden:hideAccounts) {
                Text(reason).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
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
        let bottom = [name,seat.plan,quota,state].filter { !$0.isEmpty }.joined(separator:" · ")
        return VStack(alignment:.leading,spacing:3) {
            Text(MRAccounts.text(top,hidden:hideAccounts)).font(.footnote.weight(.medium))
            Text(MRAccounts.text(bottom,hidden:hideAccounts)).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4).accessibilityElement(children:.combine)
    }
}
