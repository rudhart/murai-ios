import XCTest
@testable import MagpieRemote

final class RoutingMotionTests: XCTestCase {
    private func observation(_ fields: String) throws -> RoutingMotion.Observation {
        let json = #"{"id":7,\#(fields)}"#
        let raw = try JSONDecoder().decode(MagpieJSON.self,from:Data(json.utf8))
        let route = try XCTUnwrap(RoutingDecision.project(raw,date:{ _ in nil }))
        return RoutingMotion.Observation(route)
    }

    func testRoutingLoopsOnlyToMagpie() throws {
        var motion = RoutingMotion()
        motion.observe(try observation(#""done":false,"order":[{"id":"a"}]"#),at:0)
        for time in [0.4, 4.0] {
            let frame = try XCTUnwrap(motion.frame(at:time))
            XCTAssertEqual(frame.direction,.request)
            XCTAssertEqual(frame.positions.count,4)
            XCTAssertTrue(frame.positions.allSatisfy { $0 >= 0 && $0 <= 0.5 })
        }
        XCTAssertEqual(motion.frame(at:0.75)?.arrival,1)
    }

    func testSendingAndStreamingUseOneTrainInOppositeDirections() throws {
        var motion = RoutingMotion()
        let active = #""done":false,"tries":[{"id":"a","done":false}]"#
        motion.observe(try observation(active + #","out":0"#),at:0)
        let outgoing = try XCTUnwrap(motion.frame(at:4.15))
        XCTAssertEqual(outgoing.direction,.request)
        XCTAssertEqual(outgoing.arrival,1)
        XCTAssertEqual(outgoing.positions.count,4)
        XCTAssertTrue(outgoing.positions.contains { $0 < 0.5 })
        XCTAssertTrue(outgoing.positions.contains { $0 > 0.5 })
        XCTAssertEqual(motion.frame(at:4.5)?.arrival,2)

        for metric in [#","ttft":0"#, #","out":1"#] {
            var stream = motion
            stream.observe(try observation(active + metric),at:5)
            let incoming = try XCTUnwrap(stream.frame(at:9.15))
            XCTAssertEqual(incoming.direction,.reply)
            XCTAssertEqual(incoming.positions.count,4)
            for (blue,red) in zip(outgoing.positions,incoming.positions) {
                XCTAssertEqual(blue + red,1,accuracy:0.0001)
            }
            XCTAssertEqual(stream.frame(at:9.5)?.arrival,0)
        }
    }

    func testFirstSeenAnswerMakesOneRoundTripDespitePolls() throws {
        let answered = try observation(#""done":true,"status":200,"tries":[{"id":"a","done":true}]"#)
        var motion = RoutingMotion()
        motion.observe(answered,at:10)
        XCTAssertEqual(motion.frame(at:10.3)?.direction,.request)
        motion.observe(answered,at:11)
        XCTAssertEqual(motion.frame(at:11.5)?.direction,.reply)
        XCTAssertNil(motion.frame(at:12.4))
        motion.observe(try observation(#""done":true,"served":"cloud","out":25"#),at:14)
        XCTAssertNil(motion.frame(at:14.3))
    }

    func testSeenInProgressOnlyReturnsOnAnswer() {
        for live in [RoutingMotion.Observation.routing, .sending, .streaming] {
            var motion = RoutingMotion()
            motion.observe(live,at:0)
            motion.observe(.answered,at:2)
            XCTAssertEqual(motion.frame(at:2.3)?.direction,.reply)
            XCTAssertNil(motion.frame(at:3.2))
        }
    }

    func testFailureAndCancellationNeverReturn() throws {
        for result in [#""status":503"#, #""canceled":true"#] {
            let stopped = try observation(#""done":true,"tries":[{"id":"a","done":true}],"# + result)
            var first = RoutingMotion()
            first.observe(stopped,at:0)
            XCTAssertEqual(first.frame(at:0.6)?.direction,.request)
            XCTAssertEqual(first.frame(at:0.9)?.arrival,2)
            XCTAssertNil(first.frame(at:1.2))

            var seen = RoutingMotion()
            seen.observe(.sending,at:0)
            seen.observe(stopped,at:1)
            XCTAssertNil(seen.frame(at:1))
        }
    }

    func testNoInventedAnswerOrProvider() throws {
        var motion = RoutingMotion()
        motion.observe(try observation(#""done":true,"status":200"#),at:0)
        XCTAssertNil(motion.frame(at:0.5))
        var canceled = RoutingMotion()
        canceled.observe(try observation(#""done":true,"canceled":true"#),at:0)
        let frame = try XCTUnwrap(canceled.frame(at:0.6))
        XCTAssertTrue(frame.positions.allSatisfy { $0 <= 0.5 })
        XCTAssertNil(canceled.frame(at:1.2))
    }
}
