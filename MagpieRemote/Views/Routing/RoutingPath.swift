import SwiftUI

struct RoutingPath: View {
    let route: RoutingDecision
    let fresh: Bool
    let hidden: Bool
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
        let clock = motion
        ZStack {
            if playing && observation != nil {
                TimelineView(.animation(minimumInterval:1.0/30.0)) { tick in
                    RoutingPathFrame(route:route,hidden:hidden,frame:clock.frame(at:tick.date.timeIntervalSinceReferenceDate))
                        .id(clock.start)
                }
            } else {
                RoutingPathFrame(route:route,hidden:hidden,frame:nil)
            }
        }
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
            withAnimation(playing ? .easeInOut(duration:0.16) : nil) {
                motion = next
                playing = next.end > now
            }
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

struct RoutingPathFrame: View {
    let route: RoutingDecision
    let hidden: Bool
    let frame: RoutingMotion.Frame?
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

    private var tint: Color { frame?.direction == .reply ? RoutingColors.reply : RoutingColors.wire }

    var body: some View {
        let used = last != nil || route.answer != nil
        let layout = vertical ? AnyLayout(VStackLayout(alignment:.leading,spacing:0)) : AnyLayout(HStackLayout(alignment:.top,spacing:0))
        layout {
            node(0,client,icon:"desktopcomputer",used:true)
            if vertical { Color.clear.frame(width:36,height:24) }
            node(1,"Magpie",icon:nil,used:true)
            if vertical { Color.clear.frame(width:36,height:24) }
            node(2,destination,icon:destinationIcon,used:used)
        }.backgroundPreferenceValue(RoutingNodeBounds.self) { anchors in
            GeometryReader { proxy in
                let nodes = (0...2).compactMap { index in anchors[index].map { proxy[$0] } }
                if nodes.count == 3 {
                    Canvas { context,_ in
                        context.translateBy(x:8,y:8)
                        draw(context,nodes,used:used)
                    }.padding(-8)
                }
            }
        }.accessibilityElement(children:.ignore)
            .accessibilityLabel("From \(client) through Magpie. Last destination, \(destination).")
    }

    private func node(_ index: Int, _ title: String, icon: String?, used: Bool) -> some View {
        let layout = vertical ? AnyLayout(HStackLayout(spacing:10)) : AnyLayout(VStackLayout(spacing:6))
        let pulse = frame?.pulse(at:index) ?? 0
        return layout {
            ZStack {
                Circle().fill(MRTheme.raised)
                Circle().strokeBorder(tint.opacity(0.5 * pulse),lineWidth:1.5)
                if let icon {
                    Image(systemName:icon).font(.system(size:16,weight:.semibold))
                        .foregroundStyle(used ? RoutingColors.wire : Color.secondary)
                } else { MRSignalMark(edge:26) }
            }.frame(width:36,height:36).scaleEffect(1 + 0.035 * pulse)
            Text(title).font(.caption.weight(.semibold)).multilineTextAlignment(vertical ? .leading : .center)
                .lineLimit(vertical ? nil : 2).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:vertical ? .leading : .center)
            .anchorPreference(key:RoutingNodeBounds.self,value:.bounds) { [index:$0] }
    }

    private func draw(_ context: GraphicsContext, _ nodes: [CGRect], used: Bool) {
        for index in 0...1 {
            let wire = RoutingWire(vertical:vertical,from:nodes[index],to:nodes[index + 1])
            let train = index == 1 && frame?.hubOnly == true ? nil : frame
            wire.track(context,used:index == 0 || used,intensity:train?.intensity ?? 0)
            guard let train else { continue }
            for position in train.positions {
                let local = position * 2 - Double(index)
                if local > 0 && local < 1 {
                    wire.comet(context,at:local,reply:train.direction == .reply,tint:tint.opacity(train.intensity))
                }
            }
        }
        if let frame, let index = frame.arrival {
            let node = nodes[index]
            let center = vertical ? CGPoint(x:node.minX+18,y:node.midY) : CGPoint(x:node.midX,y:node.minY+18)
            let radius = 18 + 7 * CGFloat(frame.wave)
            let ring = CGRect(x:center.x-radius,y:center.y-radius,width:2*radius,height:2*radius)
            context.stroke(Path(ellipseIn:ring),with:.color(tint.opacity(0.45 * frame.pulse(at:index))),lineWidth:1.4)
        }
    }
}

private struct RoutingWire {
    let vertical: Bool
    let from, to: CGRect

    private var length: CGFloat { vertical ? to.minY - from.maxY : to.midX - from.midX - 44 }

    private func point(_ along: CGFloat, _ across: CGFloat = 0) -> CGPoint {
        vertical ? CGPoint(x:from.minX+18+across,y:from.maxY+along)
                 : CGPoint(x:from.midX+22+along,y:from.minY+18+across)
    }

    func track(_ context: GraphicsContext, used: Bool, intensity: Double) {
        guard length > 5 else { return }
        let color = used ? RoutingColors.wire : MRTheme.hairline
        var line = Path()
        line.move(to:point(2))
        line.addLine(to:point(length-3))
        context.stroke(line,with:.color(color.opacity(1 - 0.76 * intensity)),
                       style:StrokeStyle(lineWidth:2,lineCap:.round,dash:used ? [] : [3,5]))
        var arrow = Path()
        arrow.move(to:point(length-8,-4))
        arrow.addLine(to:point(length-3))
        arrow.addLine(to:point(length-8,4))
        context.stroke(arrow,with:.color(color.opacity(1 - intensity)),
                       style:StrokeStyle(lineWidth:2,lineCap:.round,lineJoin:.round))
    }

    func comet(_ context: GraphicsContext, at progress: Double, reply: Bool, tint: Color) {
        guard length > 5 else { return }
        let fade = min(1,progress / 0.14,(1 - progress) / 0.14)
        let x = CGFloat(progress) * length
        let radius = min(2.5,length / 14)
        let stride = min(1.45,length / 36)
        for step in 0...5 {
            let along = x + (reply ? 1 : -1) * CGFloat(step) * stride
            guard along >= 0 && along <= length else { break }
            let strength = 1 - Double(step) / 6
            let center = point(along)
            func fill(_ radius: CGFloat, _ opacity: Double) {
                let rect = CGRect(x:center.x-radius,y:center.y-radius,width:2*radius,height:2*radius)
                context.fill(Path(ellipseIn:rect),with:.color(tint.opacity(fade * opacity)))
            }
            if step == 0 { fill(radius * 2.2,0.17) }
            fill(radius * CGFloat(strength),strength)
        }
    }
}
