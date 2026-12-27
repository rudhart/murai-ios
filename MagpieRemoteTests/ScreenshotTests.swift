import SwiftUI
import UIKit
import XCTest
@testable import MagpieRemote

private final class ScreenshotVault: MagpieProfileStoring {
    private var contents = MagpieProfileVault.Contents()
    func read() throws -> MagpieProfileVault.Contents { contents }
    func save(_ updated: MagpieProfileVault.Contents) throws { contents = updated }
}

private final class ScreenshotConsole: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    static func loaded(_ path: String) -> Notification.Name { Notification.Name("ScreenshotConsole" + path) }

    override func startLoading() {
        guard let url = request.url, url.host == "example.com" || url.host == "fallback.example.com",
              request.httpMethod == "GET" || url.path == "/api/groups/history", let body = Self.responseBody(url),
              let reply = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",
                                          headerFields:["Content-Type":"application/json"]) else {
            client?.urlProtocol(self,didFailWithError:URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self,didReceive:reply,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
        NotificationCenter.default.post(name:Self.loaded(url.path),object:nil)
    }

    private static func responseBody(_ url: URL) -> String? {
        switch url.path {
        case "/api/state": return #"{"catalog":"demo","settings":{},"agents":[]}"#
        case "/api/gateway/trace": return trace(fallback:url.host == "fallback.example.com")
        case "/api/usage" where url.query?.contains("period=7d") == true:
            return #"{"calls":1940,"errors":7,"input":7940926,"output":1114052,"cache_read":72655630,"cost":1.75,"models":[]}"#
        case "/api/usage" where url.query?.contains("period=30d") == true:
            return #"{"calls":9142,"errors":47,"input":41177075,"output":3907841,"cache_read":392785012,"cost":6.96,"models":[]}"#
        case "/api/usage":
            return #"""
            {"calls":248,"errors":3,"input":102340,"output":48600,"cache_read":610176,"cost":1.82,
             "models":[{"name":"embun-2","calls":133},{"name":"senja-1","calls":85},{"name":"pagi-mini","calls":30}]}
            """#
        case "/api/usage/requests":
            return #"""
            {"total":3,"rows":[
              {"t":"2026-06-05T08:15:26Z","providerName":"Awan","model":"embun-2","status":200,"ms":1480,"in":850,"out":410,"cost":0.0062},
              {"t":"2026-06-05T08:14:10Z","providerName":"Langit","model":"senja-1","status":503,"ms":550},
              {"t":"2026-06-05T08:13:05Z","providerName":"Cerah","model":"pagi-mini","status":200,"ms":680,"in":470,"out":108,"cost":0.001}]}
            """#
        case "/api/plugins":
            return #"""
            {"plugins":[{"spec":"atlas","name":"Atlas","version":"1.4.0"},
                        {"spec":"tinta","name":"Tinta","version":"2.0.1","off":true},
                        {"spec":"lentera","name":"Lentera","version":"1.2.3"}]}
            """#
        case "/api/groups":
            return #"""
            {"groups":[
              {"id":"menulis","name":"Menulis","routing":"order","members":["awan/embun-2","langit/senja-1:high","cerah/pagi-mini"],"ready":true,
               "memberInfo":[{"id":"awan/embun-2","ready":true,"provider":"awan","name":"Awan","model":"embun-2"},
                             {"id":"langit/senja-1:high","ready":true,"provider":"langit","name":"Langit","model":"senja-1","effort":"high"},
                             {"id":"cerah/pagi-mini","ready":false,"provider":"cerah","name":"Cerah","model":"pagi-mini","providerOff":true}]},
              {"id":"auto-embun-2","name":"Embun 2","auto":true,"members":["awan/embun-2"],"ready":true,
               "memberInfo":[{"id":"awan/embun-2","ready":true,"provider":"awan","name":"Awan","model":"embun-2"}]}],
             "models":[{"id":"awan/embun-2","name":"Embun 2","provider":"awan","providerName":"Awan"},
                       {"id":"langit/senja-1","name":"Senja 1","provider":"langit","providerName":"Langit"},
                       {"id":"cerah/pagi-mini","name":"Pagi Mini","provider":"cerah","providerName":"Cerah"}]}
            """#
        case "/api/groups/history":
            return #"""
            {"versions":[
              {"v":1,"at":"2026-06-01T08:00:00Z","kind":"created","group":{"id":"menulis","name":"Menulis","members":["awan/embun-2"]}},
              {"v":2,"at":"2026-06-03T09:30:00Z","kind":"changed","group":{"id":"menulis","name":"Menulis","routing":"order","members":["awan/embun-2","langit/senja-1:high"]}},
              {"v":3,"at":"2026-06-05T07:45:00Z","kind":"changed","group":{"id":"menulis","name":"Menulis","routing":"order","members":["awan/embun-2","langit/senja-1:high","cerah/pagi-mini"]}}]}
            """#
        case "/api/providers":
            return #"""
            {"providers":[{"id":"awan","name":"Awan","models":[
              {"id":"embun-2","name":"Embun 2","on":true,"context":200000},
              {"id":"embun-mini","name":"Embun Mini","on":true,"context":128000},
              {"id":"embun-1","name":"Embun 1","on":false,"context":64000}]}]}
            """#
        case "/api/model-speeds":
            return #"{"awan/embun-2":{"ttft":1140,"tps":234.2,"n":205},"awan/embun-mini":{"ttft":420,"tps":310.5,"n":48}}"#
        default: return nil
        }
    }

    private static func trace(fallback: Bool) -> String {
        let latest = fallback
            ? #""done":false,"tries":[{"id":"b","model":"senja-1","done":true,"status":429,"ms":225},{"id":"a","model":"embun-2","done":false}]"#
            : #""done":true,"status":200,"served":"embun-2","ms":1480,"ttft":205,"tokens":1260,"out":410,"priced":true,"cost":0.0062,"tries":[{"id":"a","model":"embun-2","done":true,"status":200,"ms":1470}]"#
        let order = #"""
        [{"id":"b","provider":"langit","name":"Langit","kind":"account","who":"Raka","model":"senja-1","known":true,"used":94},
         {"id":"a","provider":"awan","name":"Awan","kind":"account","who":"Kirana","model":"embun-2","known":true,"used":34},
         {"id":"c","provider":"cerah","name":"Cerah","kind":"account","who":"Dewi","model":"pagi-mini","known":true,"used":57}]
        """#
        return #"""
        {"mine":true,"seq":52,"now":"2026-06-05T08:15:28Z","totals":{"requests":248,"rerouted":12,"errors":3},"routes":[
          {"id":1,"time":"2026-06-05T08:10:15Z","agent":"Editor","model":"pagi-mini","done":true,"ms":410,"canceled":true,"status":499},
          {"id":2,"time":"2026-06-05T08:12:15Z","agent":"Editor","group":{"name":"Menulis","routing":"order"},
           "done":true,"ms":2060,"status":200,"served":"embun-2","order":\#(order),
           "tries":[{"id":"b","done":true,"status":429},{"id":"a","done":true,"status":200}]},
          {"id":3,"time":"2026-06-05T08:13:05Z","agent":"Tablet","group":{"name":"Ringkas","routing":"smart"},
           "done":true,"ms":680,"status":200,"served":"pagi-mini","order":\#(order),"tries":[{"id":"c","done":true,"status":200}]},
          {"id":4,"time":"2026-06-05T08:14:10Z","clientName":"Laptop","group":{"name":"Riset","routing":"order"},
           "done":true,"ms":550,"status":503,"order":\#(order),
           "tries":[{"id":"b","done":true,"status":429,"ms":180},{"id":"a","done":true,"status":503,"ms":357}]},
          {"id":5,"seq":52,"time":"2026-06-05T08:15:26Z","clientName":"Tablet","agent":"Editor","model":"group/cepat",
           "group":{"name":"Cepat","routing":"smart"},"order":\#(order),\#(latest)}]}
        """#
    }
}

final class ScreenshotTests: XCTestCase {
    @MainActor private func capture<Content: View>(
        _ name: String, waitingFor path: String? = nil, dark: Bool = false, hidden: Bool = false,
        fallback: Bool = false, size: DynamicTypeSize = .large, frames: Int = 1,
        view: @MainActor (MagpieAPI) async throws -> Content
    ) async throws {
        let domain = "screenshots.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName:domain))
        defer { defaults.removePersistentDomain(forName:domain) }
        defaults.set(hidden,forKey:MRAccounts.hideKey)
        let connection = ConnectionStore(vault:ScreenshotVault(),defaults:defaults,makeAPI:{
            MagpieAPI(baseURL:$0,webKey:$1,protocolClasses:[ScreenshotConsole.self])
        })
        await connection.restore()
        let address = fallback ? "https://fallback.example.com" : "https://example.com"
        let connected = await connection.connect(address:address,webKey:"",trustExternalAuth:true)
        XCTAssertTrue(connected)
        XCTAssertEqual(connection.serverURL?.host,URL(string:address)?.host)
        XCTAssertEqual(connection.savedServers.count,1)
        let api = try XCTUnwrap(connection.api)
        let content = try await view(api)
        let root = content.environmentObject(connection).environmentObject(MRAppPrivacy())
            // A hand-made window has no SwiftUI scene; without this nothing polls.
            .environment(\.scenePhase,.active)
            .defaultAppStorage(defaults).dynamicTypeSize(size).tint(MRTheme.accent)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene:scene)
        let frame = CGRect(x:0,y:0,width:375,height:812)
        window.frame = frame
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        // Register after model checks so only the view's own GET can satisfy the wait.
        let loaded = path.map { expectation(forNotification:ScreenshotConsole.loaded($0),object:nil) }
        loaded?.assertForOverFulfill = false // Overview reads three periods at once.
        window.rootViewController = UIHostingController(rootView:root)
        window.makeKeyAndVisible()
        if let loaded { await fulfillment(of:[loaded],timeout:6) }
        // Give SwiftUI time to apply the decoded response and lay out lazy rows.
        // The routing threads take 1.1 s to draw in.
        try await Task.sleep(for:.milliseconds(1500))
        window.layoutIfNeeded()
        XCTAssertEqual(window.bounds.size,frame.size)
        for index in 1...frames {
            let png = UIGraphicsImageRenderer(size:frame.size).pngData { _ in
                XCTAssertTrue(window.drawHierarchy(in:window.bounds,afterScreenUpdates:true))
            }
            XCTAssertGreaterThan(png.count,10_000)
            let attachment = XCTAttachment(data:png,uniformTypeIdentifier:"public.png")
            attachment.name = name + (index == 1 ? "" : "-\(index)") + ".png"
            attachment.lifetime = .keepAlways
            add(attachment)
            if index < frames { try await Task.sleep(for:.milliseconds(60)) }
        }
        await connection.disconnect()
    }

    @MainActor private func routing(_ name: String, dark: Bool = false, hidden: Bool = false,
                                    fallback: Bool = false, size: DynamicTypeSize = .large, frames: Int = 1) async throws {
        try await capture(name,waitingFor:"/api/gateway/trace",dark:dark,hidden:hidden,fallback:fallback,size:size,frames:frames) { api in
            let snapshot = try await RoutingSnapshot.load(api)
            let hero = try XCTUnwrap(snapshot.featured)
            XCTAssertEqual(hero.phase,fallback ? .active : .finished)
            XCTAssertEqual(hero.failedAttemptCount,fallback ? 1 : 0)
            XCTAssertEqual(hero.outcomes.last?.destination(hidden:hidden),hidden ? "K•••a" : "Kirana")
            XCTAssertEqual(hero.unused.count,fallback ? 1 : 2)
            return NavigationStack { RoutingView() }
        }
    }

    @MainActor func testRoutingDark() async throws { try await routing("Routing-dark",dark:true) }
    @MainActor func testRoutingLight() async throws { try await routing("Routing-light") }
    @MainActor func testRoutingFallback() async throws { try await routing("Routing-fallback",fallback:true) }
    /// Consecutive frames, to look at the motion itself.
    @MainActor func testRoutingMotion() async throws { try await routing("Routing-motion",dark:true,fallback:true,frames:12) }
    @MainActor func testRoutingHidden() async throws { try await routing("Routing-hidden",hidden:true,fallback:true) }
    @MainActor func testRoutingAccessibility() async throws { try await routing("Routing-accessibility",size:.accessibility2) }

    @MainActor func testFailedDetail() async throws {
        try await capture("Routing-failed-detail") { api in
            let snapshot = try await RoutingSnapshot.load(api)
            let failed = try XCTUnwrap(snapshot.routes.first { $0.phase == .failed })
            XCTAssertEqual(failed.outcomes.map(\.http),[429,503])
            return RoutingDetail(route:failed,feed:.live)
        }
    }

    @MainActor func testOverview() async throws {
        try await capture("Overview",waitingFor:"/api/usage") { api in
            let raw = try await api.get("/api/usage")
            let summary = try PoolSummary(raw)
            XCTAssertEqual(summary.calls,248)
            XCTAssertEqual(summary.busiest.first?.name,"embun-2")
            return NavigationStack { DashboardView() }
        }
    }

    @MainActor func testUsageList() async throws {
        try await capture("Usage-list",waitingFor:"/api/usage/requests") { api in
            let raw = try await api.get("/api/usage/requests")
            let page = try LedgerPage(raw,offset:0,limit:30)
            XCTAssertEqual(page.entries.map(\.status),[200,503,200])
            return NavigationStack { UsageView() }
        }
    }

    @MainActor func testManagePlugins() async throws {
        try await capture("Manage-plugins",waitingFor:"/api/plugins") { api in
            let plugins = try await ManageCatalog.read(api,area:.plugins)
            XCTAssertEqual(plugins.map(\.title),["Atlas","Tinta","Lentera"])
            return NavigationStack { ManageListView(area:.plugins,api:api) }
        }
    }

    @MainActor private func groups(_ api: MagpieAPI) async throws -> ManageStore {
        let store = ManageStore(.groups,api:api)
        await store.load()
        XCTAssertNil(store.problem)
        XCTAssertEqual(store.entries.map(\.id),["menulis","auto-embun-2"])
        return store
    }

    @MainActor func testGroupEditor() async throws {
        try await capture("Group-editor",waitingFor:"/api/groups") { api in
            let store = try await groups(api)
            return NavigationStack { GroupEditor(store:store,recordID:"menulis") }
        }
    }

    @MainActor func testAutomaticGroupEditorDark() async throws {
        try await capture("Group-editor-automatic",waitingFor:"/api/groups",dark:true) { api in
            let store = try await groups(api)
            return NavigationStack { GroupEditor(store:store,recordID:"auto-embun-2") }
        }
    }

    @MainActor func testGroupHistory() async throws {
        try await capture("Group-history",waitingFor:"/api/groups/history") { api in
            let store = try await groups(api)
            return NavigationStack { GroupHistoryView(store:store,recordID:"menulis") }
        }
    }

    @MainActor func testProviderModels() async throws {
        try await capture("Provider-models",waitingFor:"/api/model-speeds") { api in
            let store = ManageStore(.providers,api:api)
            await store.load()
            let models = try XCTUnwrap(store.entries.first?.blocks.first { $0.id == ManageCatalog.modelBlock })
            XCTAssertEqual(models.lines.map(\.id),["embun-2","embun-mini","embun-1"])
            return NavigationStack { ProviderModelsView(store:store,recordID:"awan") }
        }
    }

    @MainActor func testPreferences() async throws {
        try await capture("Preferences") { _ in NavigationStack { MRPreferences() } }
    }
}
