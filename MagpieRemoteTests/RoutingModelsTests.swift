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
    func testChangesMergeIntoTheLastReading() throws {
        func change(_ value: String) throws -> RoutingSnapshot {
            try RoutingSnapshot.project(JSONDecoder().decode(MagpieJSON.self,from:Data(value.utf8)),partial:true)
        }
        let first = try trace(#"{"mine":true,"seq":9,"ids":[1,2,3],"routes":[{"id":1,"done":true,"status":200},{"id":2,"done":false},{"id":3,"done":false}]}"#)
        // 2 finished, 4 is new, 1 was trimmed and 3 is unchanged.
        let next = first.merging(try change(#"{"mine":true,"seq":12,"ids":[2,3,4],"routes":[{"id":2,"done":true,"status":200},{"id":4,"done":false}]}"#))
        XCTAssertEqual(next.routes.map(\.id),[4,3,2])
        XCTAssertEqual(next.routes.map(\.finished),[false,false,true])
        XCTAssertEqual(next.seq,12)
        XCTAssertEqual(next.activeCount,2)
        XCTAssertEqual(next.omittedRoutes,0)
        // Nothing happened while the server held the answer.
        XCTAssertEqual(next.merging(try change(#"{"mine":true,"seq":12,"ids":[2,3,4],"routes":[]}"#)).routes,next.routes)
        // An unreadable change is counted, not guessed.
        XCTAssertEqual(next.merging(try change(#"{"mine":true,"seq":13,"ids":[2,3,4,5],"routes":[{"id":5}]}"#)).omittedRoutes,1)
        // A restarted gateway counts from the start again.
        XCTAssertEqual(next.merging(try change(#"{"mine":true,"seq":2,"ids":[1],"routes":[{"id":1,"done":false}]}"#)).routes.map(\.id),[1])
        XCTAssertFalse(next.merging(try change(#"{"mine":false}"#)).available)
    }
    func testDestinationsAreProviderAndModelAndKeepEveryTry() throws {
        let order = ["a","b","c","d","e","f","g","h"].map { #"{"id":"\#($0)","name":"P","model":"\#($0 == "h" ? "f" : $0)","kind":"account","who":"\#($0)@example.com"}"# }.joined(separator:",")
        let route = try XCTUnwrap(trace(#"{"mine":true,"routes":[{"id":1,"done":true,"status":200,"affinity":{"why":"cache","last":"h","cacheRead":10496},"order":[\#(order)],"tries":[{"id":"h","done":true,"status":200}]}]}"#).routes.first)
        XCTAssertEqual(route.destinations(all:false).map(\.seat.model),["a","b","c","d","f"])
        // Two accounts serve the same model; the one that answered speaks for both.
        let used = try XCTUnwrap(route.destinations(all:false).last)
        XCTAssertEqual(used.accounts,2)
        XCTAssertEqual(used.seat.account,"h@example.com")
        XCTAssertTrue(used.last)
        XCTAssertEqual(route.destinations(all:true).filter(\.last).count,1)
        XCTAssertEqual(route.destinations(all:true).count,7)
        XCTAssertEqual(route.reasonText(hidden:false)?.contains("h@example.com"),true)
        XCTAssertEqual(route.reasonText(hidden:true)?.contains("example.com"),false)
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
        XCTAssertEqual(decision.seats.filter { $0.attempts == 0 }.compactMap(\.rank),[2,3,4,6])
        XCTAssertEqual(decision.outcomes.compactMap(\.rank),[1,1,5,7])
        XCTAssertTrue(decision.rerouted)
        XCTAssertEqual(decision.answer,"g")
        XCTAssertEqual(decision.failures(hidden:false),"A failed (HTTP 429) → A failed (HTTP 408) → E failed (HTTP 503) → moved to G")
        XCTAssertEqual(decision.seats.last?.status,.answered)
        XCTAssertEqual(decision.seats[0].attempts,2)
        XCTAssertEqual(decision.failedAttemptCount,3)
        XCTAssertEqual(decision.outcomes.map(\.seatID),["order-0","order-0","order-4","order-6"])
        XCTAssertEqual(decision.outcomes.map(\.http),[429,408,503,200])
        XCTAssertEqual(decision.outcomes.map(\.state),[.failed,.failed,.failed,.answered])
        XCTAssertEqual(decision.seats.compactMap(\.rank),Array(1...7))
        XCTAssertFalse(String(describing:decision).contains("private upstream body"))
    }
    func testUnmatchedLastAttemptRemainsVisibleWithoutInventingProvider() throws {
        let snapshot = try trace(#"{"mine":true,"routes":[{"id":10,"done":true,"status":200,"order":[{"id":"a"},{"id":"b"},{"id":"c"},{"id":"d"},{"id":"e"}],"tries":[{"id":"other","model":"m","done":true,"status":200}]}]}"#)
        let decision = try XCTUnwrap(snapshot.routes.first)
        XCTAssertEqual(decision.seats.last?.id,"try-0")
        XCTAssertEqual(decision.outcomes.last?.provider,"Unknown provider")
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
    func testTraceMetricsAndAnswerAreReportedByTheServer() throws {
        let snapshot = try trace(#"""
        {"mine":true,"seq":42,"now":"2026-05-01T03:10:10Z","totals":{"requests":97,"rerouted":5,"errors":0},
         "routes":[{"id":3,"done":true,"seq":41,"time":"2026-05-01T03:10:09.123Z",
          "agent":"Editor","clientName":"Tablet","callerKeyName":"Tamu","model":"cepat",
          "group":{"id":"g","name":"Cepat","routing":"smart"},"ms":820,"ttft":96,
          "tokens":450,"out":120,"cost":0.0023,"priced":true,"served":"jawaban",
          "order":[{"id":"a","provider":"Awan","who":"dewi@example.com","kind":"account","model":"alias"}],
          "tries":[{"id":"a","model":"alias","done":true,"ms":795,"served":"versi-baru"}]}]}
        """#)
        XCTAssertEqual(snapshot.now,"2026-05-01T03:10:10Z")
        XCTAssertEqual(snapshot.seq,42)
        XCTAssertEqual(snapshot.totals?.requests,97)
        XCTAssertEqual(snapshot.totals?.rerouted,5)
        XCTAssertEqual(snapshot.totals?.errors,0)
        let route = try XCTUnwrap(snapshot.featured)
        XCTAssertNotNil(route.start)
        XCTAssertEqual(route.seq,41)
        XCTAssertEqual(route.client,"Editor")
        XCTAssertEqual(route.origins,["Tamu","Tablet"])
        XCTAssertEqual(route.target,"Awan · jawaban")
        XCTAssertEqual(route.agent,"Editor")
        XCTAssertEqual(route.callerKeyName,"Tamu")
        XCTAssertEqual(route.groupID,"g")
        XCTAssertEqual(route.title,"Cepat")
        XCTAssertEqual(route.ms,820)
        XCTAssertEqual(route.ttft,96)
        XCTAssertEqual(route.tokens,450)
        XCTAssertEqual(route.out,120)
        XCTAssertEqual(route.priced,true)
        XCTAssertEqual(route.cost,0.0023)
        XCTAssertEqual(route.answer,"jawaban")
        let attempt = try XCTUnwrap(route.outcomes.last)
        XCTAssertEqual(attempt.state,.answered)
        XCTAssertEqual(attempt.ms,795)
        XCTAssertEqual(attempt.served,"versi-baru")
        XCTAssertEqual(attempt.provider,"Awan")
        XCTAssertEqual(attempt.destination(hidden:true),"Awan (d•••i)")
        XCTAssertEqual(attempt.destination(hidden:false),"Awan (dewi@example.com)")
    }

    func testMissingMetricsStayNilAndNeverImplySuccess() throws {
        let snapshot = try trace(#"{"mine":true,"routes":[{"id":1,"done":true,"tries":[{"id":"a","done":true}]}]}"#)
        XCTAssertNil(snapshot.now)
        XCTAssertNil(snapshot.totals)
        let route = try XCTUnwrap(snapshot.featured)
        XCTAssertEqual(route.client,"Client")
        XCTAssertNil(route.agent)
        XCTAssertNil(route.clientName)
        XCTAssertNil(route.callerKeyName)
        XCTAssertNil(route.groupID)
        XCTAssertNil(route.requested)
        XCTAssertNil(route.ms)
        XCTAssertNil(route.ttft)
        XCTAssertNil(route.tokens)
        XCTAssertNil(route.out)
        XCTAssertNil(route.priced)
        XCTAssertNil(route.cost)
        XCTAssertNil(route.served)
        XCTAssertNil(route.answer)
        XCTAssertNil(route.outcomes.first?.served)
        XCTAssertNil(route.outcomes.first?.ms)
    }

    func testFeaturedPrefersNewestUnfinishedAndTotalsCanBePartial() throws {
        let snapshot = try trace(#"""
        {"mine":true,"totals":{"requests":0},"routes":[
          {"id":1,"done":false},{"id":2,"done":false,"clientName":"  ","agent":"Ponsel"},
          {"id":3,"done":true,"priced":false,"cost":0.7,"tokens":0,"ms":0},
          {"id":4,"done":false,"canceled":true}]}
        """#)
        XCTAssertEqual(snapshot.featured?.id,2)
        XCTAssertEqual(snapshot.featured?.client,"Ponsel")
        XCTAssertEqual(snapshot.totals?.requests,0)
        XCTAssertNil(snapshot.totals?.rerouted)
        XCTAssertNil(snapshot.totals?.errors)
        let unpriced = snapshot.routes[1]
        XCTAssertNil(unpriced.cost)
        XCTAssertEqual(unpriced.priced,false)
        XCTAssertEqual(unpriced.tokens,0)
        XCTAssertEqual(unpriced.ms,0)
    }

    func testSameSeatRetryUsesServedModelAndDoesNotStoreFailureText() throws {
        let snapshot = try trace(#"""
        {"mine":true,"routes":[
          {"id":1,"done":true,"error":"private detail","fail":"private reason"},
          {"id":2,"done":true,"order":[{"id":"a","model":"alias","kind":"account","who":"Dewi"}],"tries":[
            {"id":"a","done":true,"fail":"private message","error":"private body"},
            {"id":"a","done":true,"model":"alias","served":"model-2"}]}]}
        """#)
        let route = try XCTUnwrap(snapshot.featured)
        XCTAssertEqual(route.id,2)
        XCTAssertFalse(route.rerouted)
        XCTAssertEqual(route.outcomes.map(\.state),[.failed,.answered])
        XCTAssertEqual(route.answer,"model-2")
        XCTAssertEqual(route.failures(hidden:true),"Provider (D•••i) failed → tried Provider (D•••i) again")
        XCTAssertFalse(String(describing:snapshot).contains("private"))
    }

    func testFlowCountsClientsAndLastProvidersAndFoldsTheRest() throws {
        func route(_ id: Int, _ client: String, _ provider: String, done: Bool = true) -> String {
            #"{"id":\#(id),"done":\#(done),"agent":"\#(client)","order":[{"id":"x","name":"Gagal","model":"m"},{"id":"y","name":"\#(provider)","model":"m"}],"tries":[{"id":"x","done":true,"status":429},{"id":"y","done":\#(done)}]}"#
        }
        let rows = [route(1,"A","P"),route(2,"A","P"),route(3,"B","Q"),route(4,"C","P"),route(5,"D","P"),route(6,"E","Q",done:false),route(8,"F","P"),route(9,"G","P"),
                    #"{"id":7,"done":false,"agent":"A"}"#]
        let flow = RoutingFlow(try trace(#"{"mine":true,"routes":["# + rows.joined(separator:",") + "]}").routes)
        XCTAssertEqual(flow.clients.map(\.name),["A","B","C","D","E","2 more"])
        XCTAssertEqual(flow.clients.map(\.count),[3,1,1,1,1,2])
        XCTAssertEqual(flow.clients.map(\.live),[true,false,false,false,true,false])
        // The failed first try is not where the request ended up.
        XCTAssertEqual(flow.providers.map(\.name),["P","Q"])
        XCTAssertEqual(flow.providers.map(\.note),["m","m"])
        XCTAssertEqual(flow.providers.map(\.count),[6,2])
        XCTAssertEqual(flow.providers.map(\.live),[false,true])
        XCTAssertEqual(flow.total,9); XCTAssertEqual(flow.active,2)
    }
    func testStrategyNamesAndReadinessForRouting() {
        XCTAssertEqual(["order","smart","manual","asSent"].map(routingStrategy),
                       ["In order","Automatic","Manual","asSent"])
        XCTAssertEqual([RoutingReadiness.off,.ready,.notReady,.unknown].map(\.title),
                       ["Off","Ready","Not ready","Unknown"])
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

