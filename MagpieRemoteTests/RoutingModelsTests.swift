import XCTest
@testable import MagpieRemote

final class RoutingModelsTests: XCTestCase {
    private func trace(_ value: String) throws -> RoutingSnapshot {
        try RoutingSnapshot.project(JSONDecoder().decode(MagpieJSON.self,from:Data(value.utf8)))
    }
    func testAvailableIdleDiffersFromUnavailable() throws {
        let live = try trace(#"{"mine":true,"routes":[],"seq":0}"#)
        XCTAssertTrue(live.available); XCTAssertTrue(live.routes.isEmpty)
        let unavailable = try trace(#"{"mine":false,"routes":[{"id":1,"done":false}]}"#)
        XCTAssertFalse(unavailable.available); XCTAssertTrue(unavailable.routes.isEmpty)
        XCTAssertThrowsError(try trace(#"{"mine":true}"#))
    }
    func testMalformedNonemptyTraceIsNotIdle() throws {
        XCTAssertThrowsError(try trace(#"{"mine":true,"routes":[null,{"id":1},{"done":false}]}"#))
        XCTAssertThrowsError(try trace(#"{"mine":true,"routes":[{"id":1,"done":false,"tries":[{"id":"a","done":false},{"id":"b"}]}]}"#))
        XCTAssertThrowsError(try trace(#"{"mine":true,"routes":[{"id":1,"done":false,"order":"bad"}]}"#))
        let empty = try trace(#"{"mine":true,"routes":null}"#)
        XCTAssertEqual(empty.omittedRoutes,0)
        XCTAssertTrue(empty.routes.isEmpty)
    }
    func testMixedTraceExplicitlyCountsOmissionsWithoutGuessing() throws {
        let partial = try trace(#"{"mine":true,"routes":[{"id":1,"done":false},{"id":1,"done":true,"status":200},{"id":2,"done":false,"tries":[{"id":"a","done":false},null]},{"id":3,"done":false}]}"#)
        XCTAssertEqual(partial.omittedRoutes,2)
        XCTAssertEqual(partial.activeCount,1)
        XCTAssertEqual(partial.routes.map(\.id),[3,1])
        XCTAssertEqual(partial.routes.map(\.phase),[.routing,.finished])
        // A corrupt newest duplicate must not revive an older active attempt.
        XCTAssertThrowsError(try trace(#"{"mine":true,"routes":[{"id":1,"done":false,"tries":[{"id":"a","done":false}]},{"id":1,"tries":[]}]}"#))
    }
    func testOnlyActualAttemptGetsLiveWireAndQuotaIsPercent() throws {
        let snapshot = try trace(#"{"mine":true,"routes":[{"id":1,"seq":4,"done":false,"agent":"Codex","model":"group/fast","group":{"name":"Fast","routing":"order"},"order":[{"id":"a","model":"a","name":"A","known":true,"used":83},{"id":"b","model":"b","name":"B","known":true,"used":25}],"tries":[{"id":"a","model":"a","done":true,"status":429,"error":"secret upstream body"},{"id":"b","model":"b","done":false}]}]}"#)
        let decision = try XCTUnwrap(snapshot.routes.first)
        XCTAssertEqual(snapshot.activeCount,1)
        XCTAssertEqual(decision.phase,.active)
        XCTAssertEqual(decision.seats.map(\.status),[.failed,.active])
        XCTAssertEqual(decision.seats[0].quota ?? -1,0.17,accuracy:0.00001)
        XCTAssertEqual(decision.seats[1].quota ?? -1,0.75,accuracy:0.00001)
    }
    func testPlannedFirstIsNotProofOfAttemptAndQuotaUnknown() throws {
        let snapshot = try trace(#"{"mine":true,"routes":[{"id":1,"done":false,"order":[{"id":"a","model":"a","used":0},{"id":"b","model":"b"}],"tries":[{"id":"b","model":"b","done":false}]}]}"#)
        let decision = try XCTUnwrap(snapshot.routes.first)
        XCTAssertEqual(decision.seats[0].status,.planned)
        XCTAssertNil(decision.seats[0].quota)
        XCTAssertEqual(decision.seats[1].status,.active)
    }
    func testAmbiguousSeatDoesNotLightWrongAccount() throws {
        let snapshot = try trace(#"{"mine":true,"routes":[{"id":1,"done":false,"order":[{"id":"a","model":"first"},{"id":"a","model":"second"}],"tries":[{"id":"a","done":false}]}]}"#)
        let decision = try XCTUnwrap(snapshot.routes.first)
        XCTAssertEqual(decision.seats.map(\.status),[.planned,.planned,.active])
        XCTAssertNil(decision.seats.last?.rank)
    }
    func testCanceledAndWaitingAreNotFailedOrProviderBound() throws {
        let result = try trace(#"{"mine":true,"routes":[{"id":1,"done":true,"canceled":true,"status":499,"tries":[{"id":"a","done":true}]},{"id":2,"done":false,"order":[{"id":"b","model":"b"}],"tries":[]}]}"#)
        XCTAssertEqual(result.activeCount,1)
        XCTAssertEqual(result.routes.map(\.phase),[.routing,.canceled])
        XCTAssertTrue(result.routes.flatMap(\.seats).allSatisfy{$0.status != .active})
    }
    func testCompletedFallbackAndRecentFailureStayVisibleBeyondFirstFour() throws {
        let snapshot = try trace(#"{"mine":true,"routes":[{"id":9,"done":true,"status":200,"order":[{"id":"a","name":"A"},{"id":"b","name":"B"},{"id":"c","name":"C"},{"id":"d","name":"D"},{"id":"e","name":"E"},{"id":"f","name":"F"},{"id":"g","name":"G","model":"g"}],"tries":[{"id":"a","done":true,"status":429,"error":"private upstream body"},{"id":"a","done":true,"status":408},{"id":"e","done":true,"status":503},{"id":"g","model":"g","done":true,"status":200}]}]}"#)
        let decision = try XCTUnwrap(snapshot.routes.first)
        XCTAssertEqual(decision.visibleSeats(limit:4).compactMap(\.rank),[1,2,3,4,5,7])
        XCTAssertEqual(decision.seats.last?.status,.answered)
        XCTAssertEqual(decision.seats[0].attempts,2)
        XCTAssertEqual(decision.failedAttemptCount,3)
        XCTAssertEqual(decision.outcomes.map(\.seatID),["order-0","order-0","order-4","order-6"])
        XCTAssertEqual(decision.outcomes.map(\.http),[429,408,503,200])
        XCTAssertEqual(decision.outcomes.map(\.state),[.failed,.failed,.failed,.answered])
        XCTAssertEqual(decision.visibleSeats(limit:12),decision.seats)
        XCTAssertFalse(String(describing:decision).contains("private upstream body"))
    }
    func testUnmatchedLastAttemptRemainsVisibleWithoutInventingProvider() throws {
        let snapshot = try trace(#"{"mine":true,"routes":[{"id":10,"done":true,"status":200,"order":[{"id":"a"},{"id":"b"},{"id":"c"},{"id":"d"},{"id":"e"}],"tries":[{"id":"other","model":"m","done":true,"status":200}]}]}"#)
        let decision = try XCTUnwrap(snapshot.routes.first)
        XCTAssertEqual(decision.visibleSeats(limit:4).last?.id,"try-0")
        XCTAssertEqual(decision.outcomes.last?.provider,"Observed attempt")
        XCTAssertNil(decision.outcomes.last?.rank)
        XCTAssertEqual(decision.outcomes.last?.state,.answered)
    }
    func testNoSuccessClaimWithoutResponseEvidenceAndFailuresPreserved() throws {
        let snapshot = try trace(#"{"mine":true,"routes":[{"id":1,"done":true,"tries":[{"id":"a","done":true}]},{"id":2,"done":true,"status":200,"tries":[{"id":"a","done":true,"status":429}]},{"id":3,"done":true,"fail":"some failure","tries":[{"id":"a","done":true}]}]}"#)
        XCTAssertEqual(snapshot.routes[0].phase,.failed)
        XCTAssertEqual(snapshot.routes[1].outcomes.last?.state,.failed)
        XCTAssertEqual(snapshot.routes[2].outcomes.last?.state,.finished)
        XCTAssertFalse(snapshot.routes.flatMap(\.outcomes).contains { $0.state == .answered })
    }
    func testGroupManualSelectionIsStaticAndUsesMemberOrder() throws {
        let json = try JSONDecoder().decode(MagpieJSON.self,from:Data(#"{"groups":[{"id":"team","ready":true,"routing":"manual","picked":"b","memberInfo":[{"id":"a","model":"First","ready":false,"on":0},{"id":"b","model":"Second","ready":true,"on":2}]}]}"#.utf8))
        let group = try XCTUnwrap(RoutingTopology.project(json).groups.first)
        XCTAssertEqual(group.members.map(\.selected),[false,true])
        XCTAssertEqual(group.members.map(\.rank),[1,2])
        XCTAssertEqual(group.members.last?.accounts,2)
    }
    func testGroupReadinessHasSameMeaningInRoutingAndManage() throws {
        let json = try JSONDecoder().decode(MagpieJSON.self,from:Data(#"{"groups":[{"id":"a"},{"id":"b","ready":false},{"id":"c","ready":true},{"id":"d","disabled":true,"ready":true}]}"#.utf8))
        let groups = try RoutingTopology.project(json).groups
        let manage = try ManageCatalog.project(json,area:.groups)
        let states = groups.map { RoutingReadiness.status(off:$0.off,ready:$0.ready).rawValue }
        XCTAssertEqual(states,["Unknown","Not ready","Ready","Off"])
        XCTAssertEqual(manage.compactMap(\.status),states)
    }
}

