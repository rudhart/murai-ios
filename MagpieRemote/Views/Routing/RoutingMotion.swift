import Foundation

/// One clock per request, with the client at 0, Magpie at 0.5 and the provider at 1.
struct RoutingMotion {
    enum Observation: Equatable {
        case routing, sending, streaming, answered, unsuccessful(attempted: Bool), unconfirmed

        init(_ route: RoutingDecision) {
            switch route.phase {
            case .routing: self = .routing
            case .active: self = route.ttft != nil || (route.out ?? 0) > 0 ? .streaming : .sending
            case .finished: self = route.answered ? .answered : .unconfirmed
            case .failed, .canceled: self = .unsuccessful(attempted:!route.outcomes.isEmpty)
            }
        }
    }

    enum Direction: Equatable { case request, reply }

    struct Frame {
        let direction: Direction
        let positions: [Double]
        let hubOnly: Bool
        let intensity: Double
        let arrival: Int?
        let wave: Double

        func pulse(at node: Int) -> Double {
            arrival == node ? sin(.pi * wave) * intensity : 0
        }
    }

    private static let pass = 1.2
    private var observation: Observation?
    private var seenLive = false
    private(set) var start = 0.0
    private(set) var end = 0.0

    mutating func observe(_ value: Observation, at time: Double) {
        guard observation != value else { return }
        observation = value
        start = time
        switch value {
        case .routing, .sending, .streaming:
            seenLive = true
            end = .infinity
        case .answered:
            end = start + (seenLive ? Self.pass : 2 * Self.pass)
        case .unsuccessful:
            end = start + (seenLive ? 0 : Self.pass)
        case .unconfirmed:
            end = start
        }
    }

    func frame(at time: Double) -> Frame? {
        guard let observation, time < end else { return nil }
        let elapsed = max(0,time - start)
        let t = elapsed.truncatingRemainder(dividingBy:Self.pass)
        let reply = observation == .streaming || (observation == .answered && (seenLive || elapsed >= Self.pass))
        let hubOnly = observation == .routing || observation == .unsuccessful(attempted:false)
        let flight = hubOnly ? 0.66 : 0.84
        let stagger = hubOnly ? 0.12 : 0.09
        let positions = (0..<4).compactMap { index -> Double? in
            let progress = (t - Double(index) * stagger) / flight
            guard (0...1).contains(progress) else { return nil }
            let eased = progress - 0.04 * sin(2 * .pi * progress)
            if reply { return 1 - eased }
            return hubOnly ? eased / 2 : eased
        }

        // Only the head of the train triggers a ring at each arrival.
        let atHub = hubOnly || t < flight
        let arrival = atHub ? 1 : (reply ? 0 : 2)
        let wave = (t - (atHub && !hubOnly ? flight / 2 : flight)) / 0.36
        let ringing = (0..<1).contains(wave)
        return Frame(direction:reply ? .reply : .request,positions:positions,hubOnly:hubOnly,
                     intensity:min(1,elapsed / 0.16,(end - time) / 0.16),
                     arrival:ringing ? arrival : nil,wave:ringing ? wave : 0)
    }
}
