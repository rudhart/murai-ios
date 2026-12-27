import XCTest
@testable import MagpieRemote

/// Contract fixtures only. Deliberately does not call a user's Magpie server.
final class ManageCatalogTests: XCTestCase {
    private func read(_ json: String, _ area: ManageArea) throws -> [ManageEntry] {
        try ManageCatalog.project(JSONDecoder().decode(MagpieJSON.self, from: Data(json.utf8)), area:area)
    }

    func testNullCollectionsAreEmptyButUnknownResponsesAreNot() throws {
        XCTAssertTrue(try read(#"{"providers":null}"#,.providers).isEmpty)
        XCTAssertThrowsError(try read(#"{"error":"Bad web key"}"#,.providers))
        XCTAssertThrowsError(try read(#"{"agents":"wrong type"}"#,.agents))
    }

    func testAgentOptionsExpandOneBasedListAndZeroBasedPool() throws {
        let entries = try read(#"{"agents":[{"id":"test","name":"Test Agent","fields":[{"key":"default","label":"Default","value":"b","list":1}]}],"optionLists":[[999,1,0,-1,0]],"options":[{"value":"a","label":"Alpha"},{"value":"b","label":"Beta"}]}"#,.agents)
        let b = try XCTUnwrap(entries.first?.blocks.first)
        XCTAssertEqual(b.lines.map(\.title), ["Beta","Alpha"])
        XCTAssertNil(b.lines[0].operation)
        let op = try XCTUnwrap(b.lines[1].operation)
        XCTAssertEqual(op.path,"/api/set")
        XCTAssertEqual(op.arguments,["agent":.string("test"),"field":.string("default"),"value":.string("a")])
    }

    func testAccountAndKeyIntentsDoNotRetainCredentials() throws {
        let entries = try read(#"{"providers":[{"id":"p","name":"Personal","key":"never-display","account":{"agent":"codex","logins":[{"user":"example","on":true}]},"keyList":[{"id":"ref-34","masked":"not-for-display","on":false}]}]}"#,.providers)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.blocks.first?.lines.first?.operation?.path,"/api/login/off")
        let key = try XCTUnwrap(entry.blocks.last?.lines.first)
        XCTAssertEqual(key.title,"Key 1")
        XCTAssertEqual(key.operation?.arguments,["ID":.string("p"), "Ref":.string("ref-34")])
        XCTAssertEqual(key.operation?.path,"/api/keys/on")
    }

    func testManualGroupPicksOnlyAvailableMembers() throws {
        let entry = try XCTUnwrap(try read(#"{"groups":[{"id":"team","routing":"manual","picked":"a","memberInfo":[{"id":"a","ready":true},{"id":"b","ready":true},{"id":"c","ready":false}]}]}"#,.groups).first)
        let lines = try XCTUnwrap(entry.blocks.first).lines
        XCTAssertNil(lines[0].operation)
        XCTAssertEqual(lines[1].operation?.arguments,["id":.string("team"),"pick":.string("b")])
        XCTAssertNil(lines[2].operation)
    }

    func testDoNotActivateFlaggedPluginsOrShowTheirOrigins() throws {
        let entry = try XCTUnwrap(try read(#"{"plugins":[{"spec":"local/private.extension","off":true,"risk":true}]}"#,.plugins).first)
        XCTAssertEqual(entry.title,"private.extension")
        XCTAssertFalse(entry.title.contains("local"))
        XCTAssertTrue(entry.commands.isEmpty)
        XCTAssertEqual(entry.blocks.first?.lines.first?.title,"Flagged by server")
    }

    func testPluginNamePrecedenceAndSpecDerivation() throws {
        let json = #"""
        {"plugins":[
            {"spec":"github:owner/from-spec","ownName":"Own Name","name":"Name","packageName":"PkgName","package":"pkg"},
            {"spec":"github:owner/from-spec-2","package":"pkg-only"},
            {"spec":"@acme/tool-x@1.2.3"},
            {"spec":"tool-x@1.2.3"},
            {"spec":"github:owner/tool-x"},
            {"spec":"github:owner/tool-x@abc123"},
            {"spec":"/home/me/tool-x"},
            {"spec":"https://host/owner/tool-x.git"},
            {"spec":"npm:@acme/tool-x@2.0.0?tag=next#readme"},
            {"spec":"/home/person@example.com/tool-x"},
            {"spec":"https://host/"},
            {"spec":"github:owner"},
            {"spec":"@acme"},
            {"spec":"/owner/.git"}
        ]}
        """#
        let titles = try read(json, .plugins).map(\.title)
        XCTAssertEqual(titles, [
            "Own Name",
            "pkg-only",
            "tool-x",
            "tool-x",
            "tool-x",
            "tool-x",
            "tool-x",
            "tool-x",
            "tool-x",
            "tool-x",
            "Installed extension",
            "Installed extension",
            "Installed extension",
            "Installed extension"
        ])
    }

    func testAPIKeyLabelsUseNameThenGuardedMaskedElseFallback() throws {
        let json = #"""
        {"providers":[{"id":"p","name":"Example","key":"raw-secret-never-shown","keyList":[
            {"id":"k1","name":"Work key","masked":"thk_…1vV0","on":true},
            {"id":"k2","masked":"thk_…1vV0","on":true},
            {"id":"k3","masked":"sk-...9999","on":true},
            {"id":"k4","masked":"sk-****9999","on":true},
            {"id":"k5","masked":"sk-••••9999","on":true},
            {"id":"k6","masked":"sk-unmasked-value","on":true},
            {"id":"k7","key":"sk-raw-secret","on":true}
        ]}]}
        """#
        let provider = try XCTUnwrap(try read(json, .providers).first)
        let titles = provider.blocks.first?.lines.map(\.title)
        XCTAssertEqual(titles, ["Work key", "thk_…1vV0", "sk-...9999", "sk-****9999", "sk-••••9999", "Key 6", "Key 7"])
    }

    func testMutationFailureMessageCarriesSanitizedServerErrorAndRefreshAdvice() {
        let fromHTTP = ManageCatalog.mutationFailureMessage(for: MagpieAPIError.http(409, detail: "Group already exists"))
        XCTAssertTrue(fromHTTP.contains("Group already exists"))
        XCTAssertTrue(fromHTTP.contains("Refresh the server state before trying again."))

        let from2xx = ManageCatalog.mutationFailureMessage(for: ManageCatalog.Failure.server("  Last  key\n\tcannot be paused  "))
        XCTAssertTrue(from2xx.contains("Last key cannot be paused"))
        XCTAssertTrue(from2xx.contains("Refresh the server state before trying again."))

        let longText = String(repeating: "x", count: 360)
        let capped = ManageCatalog.mutationFailureMessage(for: ManageCatalog.Failure.server(longText))
        XCTAssertTrue(capped.hasPrefix(String(repeating: "x", count: 300) + "\n"))
        XCTAssertFalse(capped.contains(String(repeating: "x", count: 301)))

        let generic = ManageCatalog.mutationFailureMessage(for: MagpieAPIError.http(503))
        XCTAssertEqual(generic, "Magpie did not confirm the change. Refresh the server state before trying again.")
    }

    func testAccountMaskingAndSearchDoNotRevealHiddenNames() throws {
        let json = #"""
        {"providers":[{"id":"p","name":"Provider","account":{"agent":"codex","logins":[{"user":"alice@example.com","on":true,"plan":"Plus"}]},"keyList":[{"id":"k1","name":"alice@example.com backup","on":true}]}]}
        """#
        let provider = try XCTUnwrap(try read(json, .providers).first)
        let accountLine = try XCTUnwrap(provider.blocks.first(where: { $0.title == "Signed-in accounts" })?.lines.first)
        let keyLine = try XCTUnwrap(provider.blocks.first(where: { $0.title == "API keys" })?.lines.first)

        XCTAssertEqual(accountLine.displayTitle(hideAccounts: true), "a•••e")
        XCTAssertEqual(keyLine.displayTitle(hideAccounts: true), "a•••e backup")
        XCTAssertFalse(accountLine.matchesSearch("alice", hideAccounts: true))
        XCTAssertFalse(accountLine.matchesSearch("example.com", hideAccounts: true))
        XCTAssertFalse(keyLine.matchesSearch("alice", hideAccounts: true))
        XCTAssertTrue(accountLine.matchesSearch("alice", hideAccounts: false))
        // The review sheet keeps the exact account identifier.
        XCTAssertTrue(accountLine.operation?.effect.contains("alice@example.com") == true)
    }
}

