import SwiftUI
import UIKit

private enum RoutingSegment: String, CaseIterable, Identifiable {
    case live = "Live"
    case groups = "Groups"
    var id: Self { self }
}
private enum RoutingFeedStatus: Equatable {
    case loading, live, offline, stale, unsupported, unavailable
    var title: String {
        switch self {
        case .loading: return "Connecting"
        case .live: return "Live"
        case .offline: return "Gateway unavailable"
        case .stale: return "Stale"
        case .unsupported: return "Not supported"
        case .unavailable: return "Trace unavailable"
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
    @Published private(set) var loadingTrace = false
    @Published private(set) var loadingGroups = false
    private var traceTicket = UUID()
    private var groupsTicket = UUID()
    private var failedReads = 0

    func refreshTrace(_ api: MagpieAPI) async {
        let ticket = UUID(); traceTicket = ticket; loadingTrace = true
        defer { if ticket == traceTicket { loadingTrace = false } }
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
            if let e = error as? MagpieAPIError, e == .http(404) || e == .http(405) {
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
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
                Picker("Routing view",selection:$segment) {
                    ForEach(RoutingSegment.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if connection.api == nil {
                    ContentUnavailableView("No server connected",systemImage:"antenna.radiowaves.left.and.right",
                                           description:Text("Connect to your Magpie host in Settings."))
                } else if segment == .live {
                    liveFeed
                } else { groupFeed }
            }.padding(.horizontal,16).padding(.bottom,24).frame(maxWidth:760)
            .frame(maxWidth:.infinity)
        }
        .background(MRTheme.canvas).navigationTitle("Routing")
        .privacySensitive()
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

    @ViewBuilder private var liveFeed: some View {
        VStack(alignment:.leading,spacing:10) {
            let statusLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment:.leading,spacing:6))
                : AnyLayout(HStackLayout(alignment:.firstTextBaseline))
            statusLayout {
                Text("GATEWAY DECISIONS").font(.caption2.weight(.bold)).tracking(1.4).foregroundStyle(MRTheme.accent)
                if !typeSize.isAccessibilitySize { Spacer(minLength:8) }
                let partial = store.feed == .live && (store.snapshot?.omittedRoutes ?? 0) > 0
                Label(partial ? "Partial trace" : store.feed.title,systemImage:store.feed == .live && !partial ? "waveform.path.ecg" : "circle.dotted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(store.feed == .live && !partial ? MRTheme.accent : Color.secondary)
            }
            if let result = store.snapshot {
                statusLayout {
                    Text(result.activeCount.formatted()).font(.system(.largeTitle,design:.rounded,weight:.semibold)).monospacedDigit()
                        .contentTransition(.numericText())
                    let countLabel = result.omittedRoutes > 0 ? "known in-flight decisions" : "in-flight decisions"
                    Text(fresh ? countLabel : "last seen in flight").font(.subheadline).foregroundStyle(.secondary)
                    if !typeSize.isAccessibilitySize { Spacer(minLength:0) }
                }.accessibilityElement(children:.combine)
                Text("\(result.routes.count.formatted()) readable retained requests")
                    .font(.caption).foregroundStyle(.secondary)
                if result.omittedRoutes > 0 {
                    Label("\(result.omittedRoutes.formatted()) trace records could not be shown. Counts include readable, distinct records only.",
                          systemImage:"exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if fresh {
                    Text("Refreshes about every 4s when visible").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text(store.feed == .live ? "Watching your gateway" : "A window into your pool")
                    .font(.title3.weight(.semibold))
                Text("See actual account selection, fallback and remaining quota when Magpie reports it.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let update = store.lastTrace { Text("Last read at \(update.formatted(date:.omitted,time:.standard))")
                .font(.caption2).foregroundStyle(.secondary) }
            if store.feed == .stale {
                Label("Connection changed or a read is overdue. The last snapshot may be outdated; animation is paused.",systemImage:"clock.badge.exclamationmark")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if store.feed == .offline {
                Label("Magpie Web is reachable, but no serving gateway supplied a trace.",systemImage:"exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if store.feed == .unsupported {
                Text("This server does not expose the live trace endpoint. The Groups tab still shows routing configuration.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if store.feed == .unavailable {
                Label("Couldn’t read a valid live trace. Check the connection, access permissions and server version, then pull to retry.",
                      systemImage:"exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if store.feed == .loading { ProgressView().controlSize(.small) }
        }.padding(18).frame(maxWidth:.infinity,alignment:.leading).routingSurface()
        if let routes = store.snapshot?.routes, !routes.isEmpty {
            let active = routes.filter { !$0.finished }
            let completed = routes.filter(\.finished)
            let sorted = active + completed
            let streamLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment:.leading,spacing:5)) : AnyLayout(HStackLayout())
            streamLayout {
                Text("Decision stream").font(.headline)
                if !typeSize.isAccessibilitySize { Spacer() }
                HStack(spacing:5) {
                    Circle().fill(RoutingColors.wire).frame(width:7,height:7).accessibilityHidden(true)
                    Text("Actual attempt").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.top,4)
            ForEach(Array(sorted.prefix(showCount))) { route in
                RoutingDecisionCard(route:route,fresh:fresh && !route.finished)
            }
            if sorted.count > showCount {
                Button("Show more retained decisions") { showCount += 12 }
                    .buttonStyle(.bordered).frame(maxWidth:.infinity)
            }
        } else if store.snapshot != nil {
            ContentUnavailableView(fresh ? "Quiet right now" : "No requests in the last snapshot",systemImage:"waveform.path",
                                   description:Text(fresh ? "New requests routed through this gateway will appear here." : "The live trace could not be refreshed."))
                .frame(maxWidth:.infinity)
        }
        Text("The stream shows decisions retained by the gateway, not all traffic. Ranked options are the plan, not proof they were attempted. Quota is from each recorded decision, not a live allowance check.")
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal,4)
    }

    @ViewBuilder private var groupFeed: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("CONFIGURED TOPOLOGY").font(.caption2.weight(.bold)).tracking(1.4).foregroundStyle(MRTheme.accent)
            Text("Paths your agents can take").font(.title3.weight(.semibold))
            Text("Group member order, readiness and manual selections. These are configuration, not live requests.")
                .font(.subheadline).foregroundStyle(.secondary)
            if let update = store.lastGroups {
                Text("Last read at \(update.formatted(date:.omitted,time:.standard))").font(.caption2).foregroundStyle(.secondary)
            }
            if store.groupsProblem {
                Label(store.topology == nil ? "Couldn’t read routing groups. Pull to retry." : "Unable to refresh groups. Last configuration may be stale.",
                      systemImage:"exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(18).frame(maxWidth:.infinity,alignment:.leading).routingSurface()
        if let groups = store.topology?.groups {
            if groups.isEmpty {
                ContentUnavailableView("No routing groups",systemImage:"arrow.triangle.branch",description:Text("Create or duplicate a group in Manage."))
            } else {
                ForEach(groups) { group in RoutingTopologyCard(group:group) }
            }
        } else if store.loadingGroups { ProgressView("Reading routing groups…").frame(maxWidth:.infinity) }
    }
}

private enum RoutingColors {
    // Distinct from the mint app accent: the blue highway identifies observed
    // attempts across both light and dark mode.
    static let wire = Color(uiColor:UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red:0.475,green:0.675,blue:1,alpha:1)
            : UIColor(red:0.114,green:0.341,blue:0.718,alpha:1)
    })
}
private extension View {
    func routingSurface() -> some View {
        background(MRTheme.surface,in:RoundedRectangle(cornerRadius:20,style:.continuous))
            .overlay { RoundedRectangle(cornerRadius:20,style:.continuous).strokeBorder(MRTheme.hairline,lineWidth:1).allowsHitTesting(false) }
    }
}

private struct RoutingDecisionCard: View {
    let route: RoutingDecision
    let fresh: Bool
    @State private var shown = 4
    @State private var earlierShown = 8
    @Environment(\.dynamicTypeSize) private var typeSize
    private var label: String {
        !fresh && route.phase == .active ? "Last seen in flight" : (!fresh && route.phase == .routing ? "Last seen choosing" : route.phase.rawValue)
    }
    private var statusIcon: String { switch route.phase {
        case .active: return "arrow.right.circle"
        case .routing: return "ellipsis.circle"
        case .finished: return "checkmark.circle"
        case .failed: return "exclamationmark.circle"
        case .canceled: return "xmark.circle"
    }}
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            let wide = !typeSize.isAccessibilitySize
            let layout = wide ? AnyLayout(HStackLayout(alignment:.top,spacing:8)) : AnyLayout(VStackLayout(alignment:.leading,spacing:8))
            layout {
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:6) {
                        Image(systemName:"sparkle").accessibilityHidden(true).foregroundStyle(MRTheme.accent)
                        Text(route.agent).font(.subheadline.weight(.semibold))
                    }
                    Text(route.group ?? route.requested).font(.headline)
                    if let group = route.group, route.requested != group {
                        Text(route.requested).font(.caption).foregroundStyle(.secondary)
                    }
                    if let strategy = route.strategy {
                        Text(strategy.capitalized + " routing").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
                if wide { Spacer(minLength:8) }
                VStack(alignment:wide ? .trailing : .leading,spacing:5) {
                    Label(label,systemImage:statusIcon)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(fresh && route.phase == .active ? RoutingColors.wire : Color.secondary)
                    if let start = route.start { Text(start.formatted(date:.omitted,time:.standard)).font(.caption2).foregroundStyle(.secondary).monospacedDigit() }
                    if let status = route.status { Text("HTTP \(status)").font(.caption2).foregroundStyle(.secondary) }
                }
            }.padding(.bottom,12)
            if !route.outcomes.isEmpty {
                observedAttempts.padding(.bottom,12)
            }
            if route.seats.isEmpty {
                Label(route.finished ? "No attempt recorded" : "Selecting a provider",systemImage:"arrow.triangle.branch")
                    .font(.caption).foregroundStyle(.secondary).padding(.vertical,6)
            } else {
                let visibleSeats = route.visibleSeats(limit:shown)
                let activeIndex = visibleSeats.lastIndex { $0.status == .active }
                Text("Candidate ranking").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.bottom,4)
                // Branches are local to each row. No huge SVG-equivalent
                // canvas spans a hundred accounts or an entire scroll view.
                VStack(spacing:0) {
                    ForEach(Array(visibleSeats.enumerated()),id:\.element.id) { index, seat in
                        RoutingSeatRow(seat:seat,fresh:fresh,last:index == visibleSeats.count-1,
                                       leadsToActive:fresh && activeIndex.map { index < $0 } == true)
                    }
                }
                if route.seats.count > visibleSeats.count {
                    Button {
                        shown += 8
                    } label: {
                        Label("Show more rows (\(visibleSeats.count.formatted()) of \(route.seats.count.formatted()) shown)",systemImage:"chevron.down")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(MRTheme.accent).padding(.top,4)
                }
            }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).routingSurface()
    }

    /// Independent from the planned ranking: retain repeated and unsuccessful
    /// attempts in the recorded order, with the most recent two always shown.
    private var observedAttempts: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("Recorded attempts · \(route.outcomes.count.formatted()) total · \(route.failedAttemptCount.formatted()) failed")
                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            let earlier = route.outcomes.dropLast(2)
            if !earlier.isEmpty {
                DisclosureGroup {
                    if earlier.count > earlierShown {
                        Button("Show more earlier attempts") { earlierShown += 8 }
                            .font(.caption.weight(.medium))
                            .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                    }
                    ForEach(Array(earlier.suffix(earlierShown))) { attempt in outcomeRow(attempt) }
                } label: {
                    Text("\(earlier.count.formatted()) earlier · \(earlier.filter(\.failed).count.formatted()) failed")
                        .font(.caption.weight(.medium)).frame(minHeight:44,alignment:.leading)
                }
            }
            ForEach(Array(route.outcomes.suffix(2))) { attempt in outcomeRow(attempt) }
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(MRTheme.raised,in:RoundedRectangle(cornerRadius:12,style:.continuous))
    }

    private func outcomeRow(_ attempt: RoutingAttemptOutcome) -> some View {
        let status = attempt.state == .active && !fresh ? "Last seen sending" : attempt.state.rawValue
        let result = [status, attempt.http.map { "HTTP \($0)" } ?? "",
                      attempt.failed && attempt.state != .failed ? "Failure recorded" : ""]
            .filter { !$0.isEmpty }.joined(separator:" · ")
        return VStack(alignment:.leading,spacing:3) {
            Text("\(attempt.id + 1). \(attempt.destination)").font(.subheadline.weight(.medium))
            Text(result).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.combine)
            .accessibilityLabel("Recorded attempt \(attempt.id + 1), \(attempt.destination), \(result)")
    }
}
private struct RoutingSeatRow: View {
    let seat: RoutingSeat
    let fresh: Bool
    let last: Bool
    let leadsToActive: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var active: Bool { seat.status == .active && fresh }
    private var status: String { seat.status == .active && !fresh ? "Last seen sending" : seat.status.rawValue }
    private var spokenDetails: String {
        [seat.rank.map { "Rank \($0)" } ?? "Unranked actual attempt",
         seat.label, seat.model, seat.account, seat.plan.isEmpty ? "" : "Plan: \(seat.plan)",
         status, seat.http.map { "HTTP status \($0)" } ?? "",
         seat.attempts > 0 ? "\(seat.attempts) recorded attempts" : "",
         seat.quota.map { "\($0.formatted(.percent.precision(.fractionLength(0)))) left at decision time" } ?? "Quota unknown"]
            .filter { !$0.isEmpty }.joined(separator:", ")
    }
    var body: some View {
        HStack(alignment:.center,spacing:0) {
            VStack(alignment:.leading,spacing:5) {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    if let rank = seat.rank {
                        Text(String(format:"%02d",rank))
                            .font(.caption2.monospacedDigit().weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text(seat.label).font(.subheadline.weight(.semibold))
                }
                if !seat.model.isEmpty { Text(seat.model).font(.caption).foregroundStyle(.secondary) }
                let account = [seat.account,seat.plan].filter { !$0.isEmpty }.joined(separator:" · ")
                if !account.isEmpty { Text(account).font(.caption2).foregroundStyle(.secondary) }
                let statusLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:5)) : AnyLayout(HStackLayout(spacing:5))
                statusLayout {
                    HStack(spacing:5) {
                        Circle().fill(active ? RoutingColors.wire : MRTheme.muted).frame(width:5,height:5).accessibilityHidden(true)
                        Text(status).font(.caption.weight(.medium)).foregroundStyle(active ? RoutingColors.wire : Color.secondary)
                    }
                    if let http = seat.http {
                        Text(typeSize.isAccessibilitySize ? "HTTP \(http)" : "· HTTP \(http)")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if let q = seat.quota {
                    let quotaLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) : AnyLayout(HStackLayout(spacing:8))
                    quotaLayout {
                        ProgressView(value:q).tint(MRTheme.accent).accessibilityHidden(true)
                        Text(q.formatted(.percent.precision(.fractionLength(0))) + " left")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("At decision time, \(q.formatted(.percent.precision(.fractionLength(0)))) remaining")
                }
                if seat.attempts > 1 { Text("\(seat.attempts) attempts").font(.caption2).foregroundStyle(.secondary) }
            }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
                .background(active ? RoutingColors.wire.opacity(0.09) : MRTheme.raised,in:RoundedRectangle(cornerRadius:12,style:.continuous))
                .overlay { RoundedRectangle(cornerRadius:12,style:.continuous).strokeBorder(active ? RoutingColors.wire.opacity(0.55) : Color.clear,lineWidth:1).allowsHitTesting(false) }
                .padding(.vertical,4)
        }.padding(.leading,typeSize.isAccessibilitySize ? 25 : 40).background(alignment:.leading) {
            RoutingWire(active:active,last:last,leadsToActive:leadsToActive).frame(width:typeSize.isAccessibilitySize ? 25 : 40).accessibilityHidden(true)
        }.fixedSize(horizontal:false,vertical:true)
            .accessibilityElement(children:.combine)
            .accessibilityLabel(spokenDetails)
    }
}

/// Only a current attempt animates. Offscreen lazy rows and Reduce Motion
/// use the static Canvas; no display-linked animation for planned paths.
private struct RoutingWire: View {
    let active: Bool
    let last: Bool
    var leadsToActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    private var animate: Bool { active && visible && !reduceMotion && phase == .active }

    var body: some View {
        Group {
            if animate {
                TimelineView(.animation(minimumInterval:1.0/20.0)) { tick in
                    drawing(offset:-(tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:0.7)/0.7)*8)
                }
            } else { drawing(offset:0) }
        }
        .frame(maxHeight:.infinity)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }

    private func drawing(offset: Double) -> some View {
        Canvas { context,size in
            let x: CGFloat = 9
            let middle = size.height/2
            var trunk = Path()
            trunk.move(to:CGPoint(x:x,y:0))
            trunk.addLine(to:CGPoint(x:x,y:active ? max(0,middle-12) : (last ? middle : size.height)))
            context.stroke(trunk,with:.color((leadsToActive || active) ? RoutingColors.wire.opacity(0.65) : MRTheme.hairline),style:StrokeStyle(lineWidth:1.2,lineCap:.round))
            var branch = Path()
            branch.move(to:CGPoint(x:x,y:max(0,middle-12)))
            branch.addQuadCurve(to:CGPoint(x:x+12,y:middle),control:CGPoint(x:x,y:middle))
            branch.addLine(to:CGPoint(x:size.width,y:middle))
            context.stroke(branch,with:.color(active ? RoutingColors.wire : MRTheme.muted.opacity(0.45)),
                           style:StrokeStyle(lineWidth:active ? 2:1.25,lineCap:.round,dash:[2,5],dashPhase:CGFloat(offset)))
            if active {
                context.fill(Path(ellipseIn:CGRect(x:size.width-6,y:middle-3,width:6,height:6)),with:.color(RoutingColors.wire))
            }
        }
    }
}

private struct RoutingTopologyCard: View {
    let group: RoutingTopologyGroup
    @State private var shown = 3
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            let wide = !typeSize.isAccessibilitySize
            let layout = wide ? AnyLayout(HStackLayout(alignment:.top)) : AnyLayout(VStackLayout(alignment:.leading,spacing:6))
            layout {
                VStack(alignment:.leading,spacing:4) {
                    Text(group.title).font(.headline)
                    Text(group.strategy.isEmpty ? "Default routing" : group.strategy.capitalized + " routing").font(.caption).foregroundStyle(.secondary)
                }
                if wide { Spacer(minLength:5) }
                Text(RoutingReadiness.status(off:group.off,ready:group.ready).rawValue)
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }.padding(.bottom,3)
            let members = Array(group.members.prefix(shown))
            VStack(spacing:0) {
                ForEach(Array(members.enumerated()),id:\.element.id) { index, member in
                    HStack(spacing:0) {
                        VStack(alignment:.leading,spacing:4) {
                            Text("\(member.rank) · \(member.title)").font(.subheadline.weight(.semibold))
                            if !member.provider.isEmpty && member.provider != member.title {
                                Text(member.provider).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(member.off ? "Off" : member.selected ? "Manually selected" : RoutingReadiness.status(off:false,ready:member.ready).rawValue)
                                .font(.caption.weight(.medium)).foregroundStyle(member.selected ? MRTheme.accent : Color.secondary)
                            if let count = member.accounts {
                                Text("\(count.formatted()) enabled keys or accounts").font(.caption2).foregroundStyle(.secondary)
                            }
                        }.padding(10).frame(maxWidth:.infinity,alignment:.leading).background(MRTheme.raised,in:RoundedRectangle(cornerRadius:12)).padding(.vertical,4)
                    }.padding(.leading,wide ? 40 : 25).background(alignment:.leading) {
                        RoutingWire(active:false,last:index == members.count-1).frame(width:wide ? 40 : 25).accessibilityHidden(true)
                    }.fixedSize(horizontal:false,vertical:true).accessibilityElement(children:.combine)
                }
            }
            if members.isEmpty { Text("No configured members").font(.caption).foregroundStyle(.secondary) }
            if group.members.count > shown {
                Button { shown += 8 } label: {
                    Text("Show more members (\(group.members.count))")
                        .font(.caption.weight(.medium)).frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(MRTheme.accent)
            }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).routingSurface()
    }
}

