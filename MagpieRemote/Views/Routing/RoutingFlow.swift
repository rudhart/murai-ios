import SwiftUI

/// Who sent the recent requests and which provider and model took each one last,
/// counted from the trace the screen already holds.
struct RoutingFlow: Equatable {
    struct Node: Identifiable, Equatable {
        let id: Int
        let name: String
        /// The key or computer behind a client, or a provider's model.
        let note: String
        let count: Int
        let live: Bool
    }
    let clients: [Node]
    let providers: [Node]
    let total: Int
    let active: Int

    init(_ routes: [RoutingDecision]) {
        var from: [([String], Bool)] = []
        var to: [([String], Bool)] = []
        for route in routes {
            from.append(([route.client,route.origins.first ?? ""],!route.finished))
            // A request still choosing, or never tried, has no provider yet.
            if let last = route.outcomes.last { to.append(([last.provider,last.model],route.phase == .active)) }
        }
        clients = Self.nodes(from)
        providers = Self.nodes(to)
        total = routes.count
        active = routes.filter { !$0.finished }.count
    }

    /// Six rows at most; the last one stands for everybody else.
    private static func nodes(_ seen: [([String], Bool)]) -> [Node] {
        var counts: [[String]:Int] = [:]
        var live = Set<[String]>()
        for (name, busy) in seen {
            counts[name, default:0] += 1
            if busy { live.insert(name) }
        }
        let ranked = counts.sorted { $0.value == $1.value ? $0.key.lexicographicallyPrecedes($1.key) : $0.value > $1.value }
        let shown = ranked.count > 6 ? 5 : ranked.count
        var rows: [Node] = []
        for (index, item) in ranked.prefix(shown).enumerated() {
            rows.append(Node(id:index,name:item.key[0],note:item.key[1],count:item.value,live:live.contains(item.key)))
        }
        let rest = ranked.dropFirst(shown)
        if !rest.isEmpty {
            rows.append(Node(id:shown,name:String(localized: "\(rest.count) more"),note:"",count:rest.reduce(0) { $0 + $1.value },
                             live:rest.contains { live.contains($0.key) }))
        }
        return rows
    }
}

struct RoutingFlowCard: View {
    let flow: RoutingFlow
    /// Nothing moves, and nothing is called in progress, on old data.
    let fresh: Bool
    @AppStorage(MRAccounts.hideKey) private var hideAccounts = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo:.caption) private var rowHeight: CGFloat = 42

    private var height: CGFloat { CGFloat(max(3,flow.clients.count,flow.providers.count)) * rowHeight }
    private var summary: String {
        let recent = String(localized: "Last \(flow.total.formatted()) requests")
        return fresh && flow.active > 0 ? recent + " · " + String(localized: "\(flow.active.formatted()) in progress") : recent
    }
    private var spoken: String {
        flow.providers.isEmpty ? String(localized: "\(summary). From \(list(flow.clients)). No provider yet.")
            : String(localized: "\(summary). From \(list(flow.clients)). To \(list(flow.providers)).")
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            VStack(alignment:.leading,spacing:2) {
                Text("Request flow").font(.headline)
                Text(summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if typeSize.isAccessibilitySize { plain } else { map }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).routingSurface()
            .accessibilityElement(children:.ignore).accessibilityLabel(spoken)
    }

    private var map: some View {
        HStack(spacing:8) {
            column(flow.clients,.trailing).frame(width:88)
            FlowThreads(flow:flow,rowHeight:rowHeight,fresh:fresh)
            column(flow.providers,.leading).frame(width:112)
        }.frame(height:height)
    }

    /// The largest text sizes leave no room for threads between the names.
    private var plain: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("From \(list(flow.clients))")
            if !flow.providers.isEmpty { Text("To \(list(flow.providers))") }
        }.font(.subheadline)
    }

    private func column(_ nodes: [RoutingFlow.Node], _ side: HorizontalAlignment) -> some View {
        VStack(alignment:side,spacing:0) {
            ForEach(nodes) { node in
                VStack(alignment:side,spacing:1) {
                    HStack(spacing:4) {
                        Text(MRAccounts.text(node.name,hidden:hideAccounts)).font(.caption.weight(.semibold))
                        Text(node.count.formatted()).font(.caption2.monospacedDigit()).layoutPriority(1)
                            .foregroundStyle(side == .leading ? RoutingColors.wire : Color.secondary)
                    }
                    if !node.note.isEmpty {
                        Text(MRAccounts.text(node.note,hidden:hideAccounts)).font(.caption2).foregroundStyle(.secondary)
                            .minimumScaleFactor(0.85).truncationMode(.middle)
                    }
                }.frame(maxWidth:.infinity,alignment:Alignment(horizontal:side,vertical:.center)).lineLimit(1).frame(height:rowHeight)
            }
        }
    }

    private func list(_ nodes: [RoutingFlow.Node]) -> String {
        nodes.map { node in
            let name = [node.name,node.note].filter { !$0.isEmpty }.joined(separator:" ")
            return "\(MRAccounts.text(name,hidden:hideAccounts)) \(node.count.formatted())"
        }.joined(separator:", ")
    }
}

/// One hairline, an S-curve between a name and Magpie.
private struct FlowThread {
    let from: CGPoint
    let to: CGPoint
    let opacity: Double

    var path: Path {
        let middle = (from.x + to.x)/2
        var path = Path()
        path.move(to:from)
        path.addCurve(to:to,control1:CGPoint(x:middle,y:from.y),control2:CGPoint(x:middle,y:to.y))
        return path
    }
    func point(_ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let start = u*u*u, first = 3*u*u*t, second = 3*u*t*t, end = t*t*t
        let middle = (from.x + to.x)/2
        let x = start*from.x + (first + second)*middle + end*to.x
        let y = (start + first)*from.y + (second + end)*to.y
        return CGPoint(x:x,y:y)
    }
}

private struct FlowBundle {
    let row: Int
    let out: Bool
    let live: Bool
    let dots: Int
    let threads: [FlowThread]
}

/// The threads are drawn once per reading; only the light on them is redrawn
/// each frame, and only while the reading is live and on screen.
private struct FlowThreads: View {
    let flow: RoutingFlow
    let rowHeight: CGFloat
    let fresh: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var drawn = false

    var body: some View {
        ZStack {
            Canvas { context, size in drawThreads(context,size) }
                .mask(alignment:.leading) { Rectangle().scaleEffect(x:drawn || reduceMotion ? 1 : 0,anchor:.leading) }
            if fresh && visible && !reduceMotion {
                TimelineView(.animation(minimumInterval:1.0/30.0)) { tick in
                    Canvas { context, size in drawLight(context,size,tick.date.timeIntervalSinceReferenceDate) }
                }.opacity(drawn ? 1 : 0)
            }
            hub
        }
        .onAppear {
            visible = true
            withAnimation(.easeOut(duration:1.1)) { drawn = true }
        }
        .onDisappear { visible = false }
    }

    private var hub: some View {
        MagpieAvatar(edge:28,animates:fresh)
            .frame(width:44,height:44)
            .background(MRTheme.surface,in:Circle())
            .overlay { Circle().strokeBorder(RoutingColors.wire.opacity(0.7),lineWidth:1.2) }
    }

    private func bundles(_ size: CGSize) -> [FlowBundle] {
        let most = (flow.clients + flow.providers).map(\.count).max() ?? 1
        return side(flow.clients,most,size,out:false) + side(flow.providers,most,size,out:true)
    }

    private func side(_ nodes: [RoutingFlow.Node], _ most: Int, _ size: CGSize, out: Bool) -> [FlowBundle] {
        let strands = nodes.map { max(1,Int((16 * Double($0.count)/Double(most)).rounded())) }
        let all = strands.reduce(0,+)
        let top = (size.height - CGFloat(nodes.count)*rowHeight)/2
        var used = 0
        // A fixed seed keeps the same slight unevenness on every redraw.
        var seed = out ? 11 : 7
        var result: [FlowBundle] = []
        for (row, node) in nodes.enumerated() {
            let y = top + (CGFloat(row) + 0.5)*rowHeight
            var threads: [FlowThread] = []
            for strand in 0..<strands[row] {
                seed = (seed*16807) % 2147483647
                let share: CGFloat = all > 1 ? CGFloat(used)/CGFloat(all - 1) : 0.5
                let centre = CGPoint(x:size.width/2,y:size.height*(0.22 + 0.56*share))
                let spread = (CGFloat(strand) - CGFloat(strands[row] - 1)/2)*1.4
                let uneven: CGFloat = out ? 0 : CGFloat(seed % 30 - 15)/10
                let edge = CGPoint(x:out ? size.width : 0,y:y + spread + uneven)
                let faint = out ? 0.42 : 0.14 + Double(seed % 20)/100
                let opacity = strands[row] == 1 ? 0.7 : faint
                threads.append(FlowThread(from:out ? centre : edge,to:out ? edge : centre,opacity:opacity))
                used += 1
            }
            let dots = 1 + Int((2 * Double(node.count)/Double(most)).rounded())
            result.append(FlowBundle(row:row,out:out,live:fresh && node.live,dots:dots,threads:threads))
        }
        return result
    }

    private func drawThreads(_ context: GraphicsContext, _ size: CGSize) {
        for bundle in bundles(size) {
            let tint = bundle.out || bundle.live ? RoutingColors.wire : Color.primary
            for thread in bundle.threads {
                context.stroke(thread.path,with:.color(tint.opacity(bundle.live ? 0.75 : thread.opacity)),
                               lineWidth:bundle.live ? 1 : 0.7)
            }
        }
        var line = Path()
        line.move(to:CGPoint(x:size.width/2,y:0))
        line.addLine(to:CGPoint(x:size.width/2,y:size.height))
        for y in stride(from:CGFloat(0),through:size.height,by:17) {
            line.move(to:CGPoint(x:size.width/2 - 3,y:y))
            line.addLine(to:CGPoint(x:size.width/2 + 3,y:y))
        }
        context.stroke(line,with:.color(RoutingColors.wire.opacity(0.5)),lineWidth:0.8)
    }

    private func drawLight(_ context: GraphicsContext, _ size: CGSize, _ time: Double) {
        for bundle in bundles(size) {
            // Each lap takes another strand, so the whole bundle glitters.
            let lap = bundle.live ? 1.3 : 2.6 + Double(bundle.row)*0.5
            for dot in 0..<bundle.dots {
                let run = time/lap + Double(dot)/Double(bundle.dots) + (bundle.out ? 0.5 : 0)
                let turn = Int(run.rounded(.down))
                let thread = bundle.threads[(turn*7 + dot*5) % bundle.threads.count]
                drawComet(context,thread,at:run - Double(turn),bundle)
            }
        }
        let down = (1 - cos(time*2*Double.pi/5.5))/2
        let scan = CGRect(x:size.width/2 - 1,y:CGFloat(down)*(size.height - 18),width:2,height:18)
        context.fill(Path(roundedRect:scan,cornerRadius:1),with:.color(RoutingColors.wire))
        if flow.active > 0 {
            // A request is in progress: rings leave the hub.
            let wave = (time/1.6).truncatingRemainder(dividingBy:1)
            let radius = 22 + 16*CGFloat(wave)
            let ring = CGRect(x:size.width/2 - radius,y:size.height/2 - radius,width:radius*2,height:radius*2)
            context.stroke(Path(ellipseIn:ring),with:.color(RoutingColors.wire.opacity(0.6*(1 - wave))),lineWidth:1.5)
        }
    }

    private func drawComet(_ context: GraphicsContext, _ thread: FlowThread, at progress: Double, _ bundle: FlowBundle) {
        let tint = bundle.out || bundle.live ? RoutingColors.wire : Color.primary
        let fade = min(1,progress/0.1,(1 - progress)/0.15)
        let tail = bundle.live ? 9 : 5
        for step in 0..<tail {
            let t = progress - Double(step)*0.02
            guard t >= 0 else { break }
            let left = 1 - Double(step)/Double(tail)
            let centre = thread.point(CGFloat(t))
            let radius = CGFloat((bundle.live ? 2.4 : 1.8)*(0.4 + 0.6*left))
            fill(context,centre,radius,tint.opacity(fade*left))
            if step == 0 { fill(context,centre,radius*2.6,tint.opacity(fade*0.2)) }
        }
    }

    private func fill(_ context: GraphicsContext, _ centre: CGPoint, _ radius: CGFloat, _ color: Color) {
        let box = CGRect(x:centre.x - radius,y:centre.y - radius,width:radius*2,height:radius*2)
        context.fill(Path(ellipseIn:box),with:.color(color))
    }
}
