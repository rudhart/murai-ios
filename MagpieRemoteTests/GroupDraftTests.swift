import XCTest
@testable import MagpieRemote

final class GroupDraftTests: XCTestCase {
    private func json(_ source: String) throws -> MagpieJSON {
        try JSONDecoder().decode(MagpieJSON.self,from:Data(source.utf8))
    }

    func testReplacementRetainsAllConfigurationAndOnlyExplicitMembers() throws {
        let row = try json(#"""
        {"id":"team","name":"Team","routing":"smart","members":["p/one:high#blue","q/two","group/backup"],
         "matched":["q/two"],"match":["*/two"],"placed":["q/two"],"off":true,"levels":[1,2],
         "weights":{"q/two":0.25},"classifier":"p/one","rules":[{"if":"x","use":"group/backup"}],
         "unknown":{"nested":[null,true,0.125,{"from":"keep","ready":"  A\nB  "}],"value":"é 🦜"}}
        """#)
        var raw = try XCTUnwrap(row.objectValue)
        let derived = """
        ready memberInfo holds offers shared picked windows patterns decides ref classifierFailed deciding corrections moves refind matched auto disabled pinned hidden seen spelled routedAt behindAt first
        """
        for key in derived.split(separator:" ") where key != "matched" { raw[String(key)] = .bool(true) }
        raw["from"] = .string("not-the-id")
        var draft = try GroupDraft(.object(["groups":.array([.object(raw)])]),recordID:"team")
        XCTAssertTrue(draft.automatic)
        XCTAssertFalse(draft.canSave)
        XCTAssertEqual(draft.routing,"")
        XCTAssertEqual(draft.matched,["q/two"])
        XCTAssertEqual(draft.members,["p/one:high#blue","group/backup"])
        draft.name = "Renamed"
        let op = draft.save(hidden:false)
        XCTAssertEqual(op.path,"/api/groups/save")
        XCTAssertNotNil(op.expects)
        var expected = try XCTUnwrap(row.objectValue)
        expected["matched"] = nil
        expected["members"] = .array([.string("p/one:high#blue"),.string("group/backup")])
        expected["name"] = .string("Renamed")
        XCTAssertEqual(op.arguments,expected)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let preserved = try XCTUnwrap(op.arguments["unknown"])
        XCTAssertEqual(try encoder.encode(preserved),try encoder.encode(row["unknown"]))
    }

    func testUnknownStrategyAndReviewDescribeOnlyActualDifferences() throws {
        let doc = try json(#"{"groups":[{"id":"g","name":"Before","routing":"custom-v2","members":["a/x","b/y","c/z"]}]}"#)
        var draft = try GroupDraft(doc,recordID:"g")
        XCTAssertEqual(draft.strategies.map(\.id),["","order","rotate","usage","fast","cheap","free","manual","custom-v2"])
        XCTAssertEqual(draft.strategies.last?.title,"custom-v2")
        draft.members = ["b/y","c/z","d/new"]
        let op = draft.save(hidden:false)
        XCTAssertEqual(op.arguments["routing"],.string("custom-v2"))
        XCTAssertFalse(op.effect.contains("Reorder"))
        draft.name = "After"
        draft.members = ["c/z","b/y","d/new"]
        draft.routing = "order"
        let review = draft.save(hidden:false).effect
        for text in ["Rename","Before","After","Add 1 member","Remove 1 member","Reorder","custom-v2 to In order"] {
            XCTAssertTrue(review.contains(text),review)
        }
    }

    func testManualPickChangeAndRemovalFallBackToFirstMember() throws {
        let doc = try json(#"{"groups":[{"id":"g","name":"Group","members":["p/a","p/b#two","p/c"],"routing":"manual","pick":"p/b#two"}]}"#)
        var draft = try GroupDraft(doc,recordID:"g")
        XCTAssertFalse(draft.changed)
        draft.pick = "p/c"
        XCTAssertTrue(draft.canSave)
        XCTAssertEqual(draft.save(hidden:false).arguments["pick"],.string("p/c"))
        draft.pick = "p/b#two"
        XCTAssertFalse(draft.changed)
        draft.members.remove(at:1)
        XCTAssertEqual(draft.selected,"p/a")
        XCTAssertEqual(draft.save(hidden:false).arguments["pick"],.string("p/a"))
    }

    func testHiddenReviewAndHistoryKeepAccountOutOfDisplayOnly() throws {
        let doc = try json(#"{"groups":[{"id":"g","name":"alex@example.com","members":["p/a#blue"]}]}"#)
        var draft = try GroupDraft(doc,recordID:"g")
        XCTAssertTrue(draft.maskedName(hidden:true))
        draft.routing = "manual"
        let op = draft.save(hidden:true)
        XCTAssertFalse(op.effect.contains("example.com"))
        XCTAssertFalse(op.effect.contains("blue"))
        XCTAssertEqual(GroupChoice.displayID("p/a#blue",hidden:true),"p/a#b•••e")
        XCTAssertEqual(op.arguments["name"],.string("alex@example.com"))
        XCTAssertEqual(op.arguments["pick"],.string("p/a#blue"))
    }

    func testNewIDReservesAliasesFormerNamesAndAutomaticPrefix() throws {
        let doc = try json(#"{"groups":[{"id":"MY-Auto-A.b","listedAs":"my-auto-a.B-2","former":["old","My-Auto-A.B-3"]}]}"#)
        var draft = try GroupDraft(doc,recordID:nil)
        draft.name = " ..Auto / @ A...B--... "
        draft.members = ["p/model:low#one"]
        let op = draft.save(hidden:false)
        XCTAssertEqual(op.arguments,["id":.string("my-auto-a.b-4"),"name":.string("..Auto / @ A...B--..."),
                                     "members":.array([.string("p/model:low#one")]),"routing":.string("")])
        XCTAssertEqual(op.expects?.id,"my-auto-a.b-4")
        draft.name = "... 🦜 --"
        draft.routing = "manual"
        let manual = draft.save(hidden:false)
        XCTAssertEqual(manual.arguments["id"],.string("group"))
        XCTAssertEqual(manual.arguments["pick"],.string("p/model:low#one"))
    }

    func testValidationAllowsPatternOnlyAndRequiresAChange() throws {
        var draft = try GroupDraft(try json(#"{"groups":null}"#),recordID:nil)
        draft.name = "Example"
        XCTAssertFalse(draft.canSave)
        draft.members = ["p/a"]
        XCTAssertTrue(draft.canSave)
        draft.name = " \n "
        XCTAssertFalse(draft.canSave)
        draft.name = String(repeating:"a",count:101)
        XCTAssertFalse(draft.canSave)
        draft.name.removeLast()
        XCTAssertTrue(draft.canSave)
        let doc = try json(#"{"groups":[{"id":"g","name":"Group","match":["*/a"],"members":["p/a"],"matched":["p/a"]}]}"#)
        var existing = try GroupDraft(doc,recordID:"g")
        XCTAssertFalse(existing.canSave)
        existing.routing = "rotate"
        XCTAssertTrue(existing.canSave)
        XCTAssertEqual(existing.save(hidden:false).arguments["members"],.array([]))
    }

    private func assertConflict(_ baseline: GroupBaseline, _ source: String, contains text: String) throws {
        let doc = try json(source)
        XCTAssertThrowsError(try baseline.verify(doc)) { error in
            guard case let ManageCatalog.Failure.server(reason) = error else {
                return XCTFail("Expected a server conflict")
            }
            XCTAssertTrue(reason?.contains(text) == true)
        }
    }

    func testEditBaselineIgnoresDerivedStateButDetectsChangesAndDeletion() throws {
        let doc = try json(#"{"groups":[{"id":"g","name":"Group","members":["p/a"],"match":["q/*"],"extra":{"x":1}}]}"#)
        var draft = try GroupDraft(doc,recordID:"g")
        draft.name = "Revised"
        let baseline = try XCTUnwrap(draft.save(hidden:false).expects)
        try baseline.verify(doc)
        try baseline.verify(json(#"{"groups":[{"id":"g","name":"Group","members":["p/a","q/b"],"matched":["q/b"],"match":["q/*"],"extra":{"x":1},"ready":false,"picked":"p/a"}]}"#))
        try assertConflict(baseline,#"{"groups":[{"id":"g","name":"Group","members":["p/a"],"match":["q/*"],"extra":{"x":2}}]}"#,contains:"changed")
        try assertConflict(baseline,#"{"groups":[{"id":"other","listedAs":"g"}]}"#,contains:"removed")
        XCTAssertThrowsError(try GroupDraft(try json(#"{"groups":[]}"#),recordID:"g"))
    }

    func testNewBaselineRefusesTakenIDAndMalformedReply() throws {
        let doc = try json(#"{"groups":[]}"#)
        var draft = try GroupDraft(doc,recordID:nil)
        draft.name = "New group"
        draft.members = ["p/model"]
        let expected = try XCTUnwrap(draft.save(hidden:false).expects)
        try expected.verify(doc)
        try assertConflict(expected,#"{"groups":[{"id":"NEW-GROUP"}]}"#,contains:"taken")
        try assertConflict(expected,#"{"groups":[{"id":"other","listedAs":"New-group"}]}"#,contains:"taken")
        try assertConflict(expected,#"{"groups":[{"id":"other","former":["NEW-group"]}]}"#,contains:"taken")
        XCTAssertThrowsError(try expected.verify(.object([:])))
        XCTAssertThrowsError(try expected.verify(json(#"{"groups":[{}]}"#)))
    }

    func testChoicesExcludeSelfAndResolveMemberTestTargets() throws {
        let doc = try json(#"""
        {"groups":[{"id":"g","name":"Group","members":["p/x:high#blue","q/y","group/b"],
          "memberInfo":[{"id":"p/x:high#blue","ready":true,"provider":"real-p","model":"real-x","name":"Provider P","account":"real-p/other"},
                        {"id":"q/y","ready":true,"providerOff":true,"modelTest":"batch"},
                        {"id":"group/b","group":true,"name":"Nested","ready":true}]},
          {"id":"b","name":"Backup","ready":true}],
         "models":[{"id":"p/x","name":"Model X","provider":"p","providerName":"P"},
                   {"id":"q/y","provider":"q"},{"id":"z/family/model","provider":"z","providerName":"Provider Z"},
                   {"id":"r/s","modelTest":"batch"}]}
        """#)
        let draft = try GroupDraft(doc,recordID:"g")
        XCTAssertEqual(draft.choices.map(\.id),["p/x","q/y","z/family/model","r/s","group/b"])
        let member = try XCTUnwrap(draft.byID["p/x:high#blue"])
        XCTAssertEqual(member.provider,"real-p")
        XCTAssertEqual(member.providerName,"Provider P")
        XCTAssertEqual(member.name,"Model X:high")
        XCTAssertEqual(member.model,"real-x")
        XCTAssertEqual(member.account,"blue")
        XCTAssertTrue(member.ready && member.testable)
        XCTAssertFalse(member.title(hidden:true).contains("blue"))
        XCTAssertEqual(draft.byID["z/family/model"]?.model,"family/model")
        XCTAssertEqual(draft.byID["q/y"]?.ready,false)
        XCTAssertEqual(draft.byID["group/b"]?.name,"Nested")
        for id in ["q/y","r/s","group/b"] { XCTAssertEqual(draft.byID[id]?.testable,false) }
    }

    func testModelIDWithItsOwnColonIsNotCutShort() throws {
        let doc = try json(#"""
        {"groups":[{"id":"g","name":"G","members":["o/v/m:free","o/v/m:free:high#blue"]}],
         "models":[{"id":"o/v/m:free","name":"M Free","provider":"o"}]}
        """#)
        let draft = try GroupDraft(doc,recordID:"g")
        let plain = try XCTUnwrap(draft.byID["o/v/m:free"])
        XCTAssertEqual(plain.model,"v/m:free"); XCTAssertEqual(plain.name,"M Free")
        let effort = try XCTUnwrap(draft.byID["o/v/m:free:high#blue"])
        XCTAssertEqual(effort.model,"v/m:free"); XCTAssertEqual(effort.name,"M Free:high"); XCTAssertEqual(effort.account,"blue")
    }

    func testHistoryNewestFirstAndRestoreTargetsCurrentID() throws {
        let doc = try json(#"""
        {"versions":[
          {"v":1,"kind":"before","at":"2026-01-02T03:04:05Z","group":{"id":"old","members":["p/a#blue"],"routing":"smart"}},
          {"v":2,"kind":"found","at":"2026-01-02T03:05:05.123Z","group":{"members":[]}},
          {"v":3,"kind":"restored","from":1,"at":"2026-01-02T04:06:05+01:00","group":{"routing":"manual"}}]}
        """#)
        XCTAssertEqual(GroupVersion.request(recordID:"now"),.object(["id":.string("now")]))
        let versions = try GroupVersion.parse(doc)
        XCTAssertEqual(versions.map(\.id),[3,2,1])
        XCTAssertEqual(versions.map(\.title),["Restored from version 1","Found by Magpie","Before the first change"])
        XCTAssertEqual(versions.map(\.strategy),["Manual","Quota first","Quota first"])
        let old = try XCTUnwrap(versions.last)
        XCTAssertEqual(old.members,["p/a#blue"])
        let op = old.restore(recordID:"now")
        XCTAssertEqual(op.path,"/api/groups/restore")
        XCTAssertEqual(op.arguments,["id":.string("now"),"version":.number(1)])
        XCTAssertTrue(op.caution)
        XCTAssertTrue(op.effect.contains("undo"))
        XCTAssertTrue(try GroupVersion.parse(json(#"{"versions":[]}"#)).isEmpty)
        XCTAssertThrowsError(try GroupVersion.parse(.object([:])))
    }

    func testDeleteHideAndRefindAreCautiousAndUseOnlyGroupID() throws {
        let doc = try json(#"{"groups":[{"id":"manual","refind":true},{"id":"automatic","auto":true}]}"#)
        let entries = try ManageCatalog.project(doc,area:.groups)
        let manual = try XCTUnwrap(entries.first)
        let automatic = try XCTUnwrap(entries.last)
        for entry in entries {
            let op = try XCTUnwrap(entry.commands.first { $0.path == "/api/groups/delete" })
            XCTAssertEqual(op.label,entry.id == "automatic" ? "Hide automatic group" : "Delete group")
            XCTAssertTrue(op.caution)
            XCTAssertEqual(op.arguments,["id":.string(entry.id)])
        }
        let refind = try XCTUnwrap(manual.commands.first { $0.path == "/api/groups/refind" })
        XCTAssertEqual(refind.label,"Give back to Magpie")
        XCTAssertTrue(refind.caution)
        XCTAssertEqual(refind.arguments,["id":.string("manual")])
        XCTAssertFalse(automatic.commands.contains { $0.path == "/api/groups/refind" })
    }
}
