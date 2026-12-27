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
        XCTAssertEqual(entry.title,"Installed extension")
        XCTAssertTrue(entry.commands.isEmpty)
        XCTAssertEqual(entry.blocks.first?.lines.first?.title,"Flagged by server")
    }
}

