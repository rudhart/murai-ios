import SwiftUI

struct RoutingPath: View {
    let route: RoutingDecision
    let fresh: Bool
    let hidden: Bool
    var all = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    @State private var inViewport = false
    @State private var motion = RoutingMotion()
    @State private var playing = false

    private var observation: RoutingMotion.Observation? {
        guard fresh, visible, inViewport, !reduceMotion, phase == .active else { return nil }
        return RoutingMotion.Observation(route)
    }

    var body: some View {
        RoutingPathFrame(route:route,fresh:fresh,hidden:hidden,all:all,
                         motion:playing && observation != nil ? motion : nil)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .onGeometryChange(for:Bool.self) { proxy in
            guard let viewport = proxy.bounds(of:.scrollView) else { return true }
            return viewport.intersects(CGRect(origin:.zero,size:proxy.size))
        } action: { inViewport = $0 }
        .task(id:observation) {
            guard let observation else { playing = false; return }
            let now = Date.timeIntervalSinceReferenceDate
            var next = motion
            next.observe(observation,at:now)
            motion = next
            playing = next.end > now
            guard next.end.isFinite, next.end > now else { return }
            do { try await Task.sleep(for:.seconds(next.end - now)) } catch { return }
            playing = false
        }
    }
}

private struct RoutingNodeBounds: PreferenceKey {
    static var defaultValue: [Int:Anchor<CGRect>] { [:] }
    static func reduce(value: inout [Int:Anchor<CGRect>], nextValue: () -> [Int:Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The client and Magpie, then every place the request went or could go next.
/// Only the canvas behind them is redrawn while something moves.
struct RoutingPathFrame: View {
    let route: RoutingDecision
    let fresh: Bool
    let hidden: Bool
    var all = false
    var motion: RoutingMotion? = nil
    /// One moment of the motion, drawn still.
    var still: RoutingMotion.Frame? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    private var vertical: Bool { typeSize.isAccessibilitySize }
    private var client: String { MRAccounts.text(route.client,hidden:hidden) }
    private var origin: String { MRAccounts.text(route.origins.joined(separator:" · "),hidden:hidden) }

    var body: some View {
        let seats = route.destinations(all:all)
        let target = seats.firstIndex(where:\.last) ?? (seats.isEmpty && route.answer != nil ? 0 : nil)
        let source = [client,origin].filter { !$0.isEmpty }.joined(separator:", ")
        let layout = vertical ? AnyLayout(VStackLayout(alignment:.leading,spacing:24)) : AnyLayout(HStackLayout(alignment:.top,spacing:0))
        VStack(alignment:.leading,spacing:26) {
            layout {
                node(0,client,note:origin,icon:"desktopcomputer")
                node(1,"Magpie",note:route.group ?? "",icon:nil)
            }.accessibilityElement(children:.ignore)
                .accessibilityLabel("From \(source) through Magpie.")
            VStack(spacing:8) {
                if seats.isEmpty { waiting }
                ForEach(Array(seats.enumerated()),id:\.element.id) { index, item in
                    row(index,item,target:index == target)
                }
            }.padding(.leading,28)
        }.backgroundPreferenceValue(RoutingNodeBounds.self) { anchors in
            GeometryReader { proxy in
                let bounds = anchors.mapValues { proxy[$0] }
                if let motion {
                    TimelineView(.animation(minimumInterval:1.0/30.0)) { tick in
                        canvas(bounds,seats,target,motion.frame(at:tick.date.timeIntervalSinceReferenceDate))
                    }
                } else {
                    canvas(bounds,seats,target,still)
                }
            }
        }
    }

    private func node(_ index: Int, _ title: String, note: String, icon: String?) -> some View {
        let layout = vertical ? AnyLayout(HStackLayout(spacing:10)) : AnyLayout(VStackLayout(spacing:6))
        return layout {
            ZStack {
                Circle().fill(MRTheme.raised)
                if let icon {
                    Image(systemName:icon).font(.system(size:16,weight:.semibold)).foregroundStyle(RoutingColors.wire)
                } else { MRSignalMark(edge:26) }
            }.frame(width:36,height:36)
            VStack(alignment:vertical ? .leading : .center,spacing:1) {
                Text(title).font(.caption.weight(.semibold))
                if !note.isEmpty { Text(note).font(.caption2).foregroundStyle(.secondary) }
            }.multilineTextAlignment(vertical ? .leading : .center)
                .lineLimit(vertical ? nil : 2).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:vertical ? .leading : .center)
            .anchorPreference(key:RoutingNodeBounds.self,value:.bounds) { [index:$0] }
    }

    /// No plan was recorded, or the server is still making one.
    private var waiting: some View {
        let text = route.answer.map { MRAccounts.text($0,hidden:hidden) }
            ?? (route.finished ? String(localized: "Not recorded") : String(localized: "Choosing a provider"))
        return Label(text,systemImage:"ellipsis").font(.footnote.weight(.semibold))
            .padding(10).frame(maxWidth:.infinity,alignment:.leading)
            .background(MRTheme.raised,in:RoundedRectangle(cornerRadius:12))
            .anchorPreference(key:RoutingNodeBounds.self,value:.bounds) { [2:$0] }
    }

    private func row(_ index: Int, _ item: RoutingDestination, target: Bool) -> some View {
        let seat = item.seat
        let several = item.accounts > 1
        // Which account it is matters once it was tried, or when it is the only one.
        let account = several && seat.attempts == 0 ? "" : MRAccounts.label(seat.account,hidden:hidden)
        let detail = [account,several ? String(localized: "\(item.accounts) accounts or keys") : ""].filter { !$0.isEmpty }.joined(separator:" · ")
        let layout = vertical ? AnyLayout(VStackLayout(alignment:.leading,spacing:6)) : AnyLayout(HStackLayout(spacing:10))
        return layout {
            ProviderLogo(icon:seat.icon,size:28)
            VStack(alignment:.leading,spacing:2) {
                Text(MRAccounts.text(seat.label,hidden:hidden)).font(.footnote.weight(.semibold))
                if !seat.model.isEmpty { Text(seat.model).font(.caption.weight(.medium)) }
                if !detail.isEmpty { Text(MRAccounts.text(detail,hidden:hidden)).font(.caption2).foregroundStyle(.secondary) }
            }.lineLimit(vertical ? nil : 1)
            if !vertical { Spacer(minLength:0) }
            state(seat).font(.caption2.weight(.semibold)).layoutPriority(1)
        }.padding(8).frame(maxWidth:.infinity,alignment:.leading)
            .background(MRTheme.raised,in:RoundedRectangle(cornerRadius:12))
            .overlay {
                RoundedRectangle(cornerRadius:12)
                    .strokeBorder(target ? color(seat) : Color.clear,lineWidth:1.2).allowsHitTesting(false)
            }
            .anchorPreference(key:RoutingNodeBounds.self,value:.bounds) { [index + 2:$0] }
            .accessibilityElement(children:.combine)
    }

    @ViewBuilder private func state(_ seat: RoutingSeat) -> some View {
        let code = seat.status == .failed ? seat.http.map { " · \($0)" } ?? "" : ""
        let title = !fresh && seat.status == .active ? String(localized: "Last tried") : seat.status.title
        if let icon = symbol(seat) {
            Label(title + code,systemImage:icon).foregroundStyle(color(seat))
        } else {
            Text(title).foregroundStyle(.secondary)
        }
    }

    private func symbol(_ seat: RoutingSeat) -> String? {
        switch seat.status {
        case .answered: return "checkmark.circle.fill"
        case .active: return "arrow.right.circle"
        case .failed: return "exclamationmark.triangle.fill"
        case .canceled: return "xmark.circle"
        case .resting: return "moon.zzz"
        default: return nil
        }
    }

    private func color(_ seat: RoutingSeat) -> Color {
        switch seat.status {
        case .answered: return MRTheme.accent
        case .failed: return .red
        case .resting, .canceled: return .secondary
        default: return RoutingColors.wire
        }
    }

    /// Drawn 8 pt past its edges, where the rings need room.
    private func canvas(_ bounds: [Int:CGRect], _ seats: [RoutingDestination], _ target: Int?, _ frame: RoutingMotion.Frame?) -> some View {
        Canvas { context, _ in
            var context = context
            context.translateBy(x:8,y:8)
            draw(context,bounds,seats,target,frame)
        }.padding(-8)
    }

    private func draw(_ context: GraphicsContext, _ bounds: [Int:CGRect], _ seats: [RoutingDestination], _ target: Int?, _ frame: RoutingMotion.Frame?) {
        guard let from = bounds[0], let hub = bounds[1] else { return }
        let tint = frame?.direction == .reply ? RoutingColors.reply : RoutingColors.wire
        let intensity = frame?.intensity ?? 0
        let entry = RoutingWire(from:from,hub:hub,vertical:vertical)
        entry.stroke(context,RoutingColors.wire,intensity)

        // A failed last attempt still carries the comet, but its wire stays red.
        let blue = route.phase == .failed || route.outcomes.last?.state == .failed ? nil : target
        var exit: RoutingWire?
        var failed = Path()
        var spare = Path()
        for index in 0..<max(1,seats.count) {
            guard let row = bounds[index + 2] else { continue }
            let wire = RoutingWire(hub:hub,row:row,vertical:vertical)
            if index == target { exit = wire }
            if index == blue { continue }
            if index < seats.count && seats[index].seat.attempts > 0 {
                failed.addPath(wire.path)
                failed.addPath(wire.arrow)
            } else { spare.addPath(wire.path) }
        }

        // Reserve the full stroke even when the moving wire is translucent.
        var occupied = Path()
        if blue != nil, let exit {
            exit.stroke(context,RoutingColors.wire,frame?.hubOnly == true ? 0 : intensity)
            occupied = exit.path.strokedPath(RoutingWire.style)
        }
        if !failed.isEmpty {
            let red = failed.strokedPath(RoutingWire.style)
            context.fill(red.subtracting(occupied),with:.color(.red.opacity(0.7)))
            occupied.addPath(red)
        }
        if !spare.isEmpty {
            let grey = spare.strokedPath(StrokeStyle(lineWidth:1.2))
            context.fill(grey.subtracting(occupied),with:.color(Color.secondary.opacity(0.35)))
        }

        guard let frame else { return }
        for position in frame.positions {
            let past = position > 0.5
            let local = position * 2 - (past ? 1 : 0)
            guard local > 0, local < 1 else { continue }
            (past ? exit : entry)?.comet(context,at:local,reply:frame.direction == .reply,tint:tint.opacity(intensity))
        }
        guard let index = frame.arrival else { return }
        let ring = tint.opacity(0.6 * frame.pulse(at:index))
        let grow = CGFloat(frame.wave)
        if index < 2 {
            let node = index == 0 ? from : hub
            let center = CGPoint(x:vertical ? node.minX + 18 : node.midX,y:vertical ? node.midY : node.minY + 18)
            let radius = 18 + 7 * grow
            context.stroke(Path(ellipseIn:CGRect(x:center.x - radius,y:center.y - radius,width:2*radius,height:2*radius)),
                           with:.color(ring),lineWidth:1.4)
        } else if let row = target.flatMap({ bounds[$0 + 2] }) {
            context.stroke(Path(roundedRect:row.insetBy(dx:-5*grow,dy:-5*grow),cornerRadius:12 + 5*grow),
                           with:.color(ring),lineWidth:1.4)
        }
    }
}

private struct RoutingWire {
    static let style = StrokeStyle(lineWidth:2,lineCap:.round,lineJoin:.round)
    let path: Path
    let length: CGFloat
    private let end: CGPoint
    private let down: Bool

    /// Client to Magpie.
    init(from: CGRect, hub: CGRect, vertical: Bool) {
        let start = vertical ? CGPoint(x:from.minX + 18,y:from.maxY + 2) : CGPoint(x:from.midX + 24,y:from.minY + 18)
        end = vertical ? CGPoint(x:start.x,y:hub.minY - 3) : CGPoint(x:hub.midX - 25,y:start.y)
        down = vertical
        length = max(0,vertical ? end.y - start.y : end.x - start.x)
        var line = Path()
        line.move(to:start)
        line.addLine(to:end)
        path = line
    }

    /// Magpie, down the rail on the left, to one row.
    init(hub: CGRect, row: CGRect, vertical: Bool) {
        let start = CGPoint(x:vertical ? hub.minX + 18 : hub.midX,y:hub.maxY + 3)
        let rail = row.minX - 20
        let turn = start.y + 10
        let bend = min(10,(start.x - rail)/2)
        end = CGPoint(x:row.minX - 3,y:row.midY)
        down = false
        length = max(0,start.x - rail) + max(0,end.y - start.y) + (end.x - rail)
        var line = Path()
        line.move(to:start)
        line.addQuadCurve(to:CGPoint(x:start.x - bend,y:turn),control:CGPoint(x:start.x,y:turn))
        line.addLine(to:CGPoint(x:rail + bend,y:turn))
        line.addQuadCurve(to:CGPoint(x:rail,y:turn + bend),control:CGPoint(x:rail,y:turn))
        line.addLine(to:CGPoint(x:rail,y:end.y - 8))
        line.addQuadCurve(to:CGPoint(x:rail + 8,y:end.y),control:CGPoint(x:rail,y:end.y))
        line.addLine(to:end)
        path = line
    }

    var arrow: Path {
        var arrow = Path()
        arrow.move(to:CGPoint(x:end.x - (down ? 4 : 5),y:end.y - (down ? 5 : 4)))
        arrow.addLine(to:end)
        arrow.addLine(to:CGPoint(x:end.x + (down ? 4 : -5),y:end.y + (down ? -5 : 4)))
        return arrow
    }

    func stroke(_ context: GraphicsContext, _ color: Color, _ intensity: Double) {
        guard length > 5 else { return }
        context.stroke(path,with:.color(color.opacity(1 - 0.76 * intensity)),style:Self.style)
        context.stroke(arrow,with:.color(color.opacity(1 - intensity)),style:Self.style)
    }

    func comet(_ context: GraphicsContext, at progress: Double, reply: Bool, tint: Color) {
        guard length > 5 else { return }
        let fade = min(1,progress / 0.14,(1 - progress) / 0.14)
        let radius = min(2.5,length / 14)
        let stride = min(1.45,length / 36) / length
        for step in 0...5 {
            let along = CGFloat(progress) + (reply ? 1 : -1) * CGFloat(step) * stride
            guard along > 0, along <= 1, let center = path.trimmedPath(from:0,to:along).currentPoint else { break }
            let strength = 1 - Double(step) / 6
            func fill(_ radius: CGFloat, _ opacity: Double) {
                let rect = CGRect(x:center.x-radius,y:center.y-radius,width:2*radius,height:2*radius)
                context.fill(Path(ellipseIn:rect),with:.color(tint.opacity(fade * opacity)))
            }
            if step == 0 { fill(radius * 2.2,0.17) }
            fill(radius * CGFloat(strength),strength)
        }
    }
}
