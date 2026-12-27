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
              request.httpMethod == "GET" || url.path == "/api/groups/history", let response = Self.response(url),
              let reply = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",
                                          headerFields:["Content-Type":response.mime]) else {
            client?.urlProtocol(self,didFailWithError:URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self,didReceive:reply,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:response.data)
        client?.urlProtocolDidFinishLoading(self)
        NotificationCenter.default.post(name:Self.loaded(url.path),object:nil)
    }

    private static func response(_ url: URL) -> (mime: String, data: Data)? {
        switch url.path {
        case "/icons/cloud.svg":
            let svg = ##"""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32" fill="#7026ea">
              <path d="M8 26a7 7 0 0 1-1-14 10 10 0 0 1 19 2 6 6 0 0 1-1 12Z"/>
            </svg>
            """##
            return ("image/svg+xml", Data(svg.utf8))
        case "/api/icons/sun.webp":
            let png = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
                let canvas = context.cgContext
                canvas.setFillColor(red: 1, green: 0.4, blue: 0, alpha: 1)
                canvas.translateBy(x: 32, y: 32)
                canvas.fillEllipse(in: CGRect(x: -18, y: -18, width: 36, height: 36))
                for _ in 0..<8 {
                    canvas.fill(CGRect(x: -3, y: 22, width: 6, height: 10))
                    canvas.rotate(by: .pi / 4)
                }
            }
            return ("image/png", png)
        default:
            guard let body = responseBody(url) else { return nil }
            return ("application/json", Data(body.utf8))
        }
    }

    private static func responseBody(_ url: URL) -> String? {
        switch url.path {
        case "/api/state": return #"{"catalog":"demo","settings":{},"agents":[]}"#
        case "/api/gateway/trace": return trace(fallback:url.host == "fallback.example.com")
        case "/api/usage" where url.query?.contains("period=7d") == true:
            return #"{"calls":1940,"errors":7,"input":7940926,"output":1114052,"cache_read":72655630,"cost":1.75,"models":[],"series":[{"time":"2026-12-21T00:00:00Z","input":1064000,"output":148960},{"time":"2026-12-22T00:00:00Z","input":545000,"output":76300},{"time":"2026-12-23T00:00:00Z","input":2192000,"output":306880},{"time":"2026-12-24T00:00:00Z","input":1710000,"output":239400},{"time":"2026-12-25T00:00:00Z","input":1183000,"output":165620},{"time":"2026-12-26T00:00:00Z","input":1032000,"output":144480},{"time":"2026-12-27T00:00:00Z","input":212000,"output":29680}]}"#
        case "/api/usage" where url.query?.contains("period=30d") == true:
            return #"{"calls":9142,"errors":47,"input":41177075,"output":3907841,"cache_read":392785012,"cost":6.96,"models":[]}"#
        case "/api/usage":
            return #"""
            {"calls":248,"errors":3,"input":102340,"output":48600,"cache_read":610176,"cost":1.82,"series":[{"time":"2026-12-27T00:00:00Z","input":29000,"output":4060},{"time":"2026-12-27T01:00:00Z","input":2000,"output":280},{"time":"2026-12-27T02:00:00Z","input":9000,"output":1260},{"time":"2026-12-27T03:00:00Z","input":0,"output":0},{"time":"2026-12-27T04:00:00Z","input":0,"output":0},{"time":"2026-12-27T05:00:00Z","input":0,"output":0},{"time":"2026-12-27T06:00:00Z","input":4000,"output":560},{"time":"2026-12-27T07:00:00Z","input":18000,"output":2520},{"time":"2026-12-27T08:00:00Z","input":41000,"output":5740},{"time":"2026-12-27T09:00:00Z","input":33000,"output":4620},{"time":"2026-12-27T10:00:00Z","input":12000,"output":1680},{"time":"2026-12-27T11:00:00Z","input":3000,"output":420}],
             "models":[{"name":"embun-2","calls":133},{"name":"senja-1","calls":85},{"name":"pagi-mini","calls":30}]}
            """#
        case "/api/groups/saved":
            return #"{"period":"30d","cost":5.2765,"alone":8.9734,"calls":4572,"groups":[]}"#
        case "/api/usage/quotas":
            return #"""
            [{"provider":"awan","name":"Awan","icon":"cloud","plan":"Free plan","user":"dewi","readAt":"2026-06-05T08:15:26Z",
              "checkin":{"at":"2026-06-04T03:59:37Z","outcome":"claimed"},
              "windows":[{"name":"Credits","used":1.04,"display":"2.6 / 250","resetsAt":"2026-06-30T15:59:59Z","runsOut":27.4,"runsOutAt":"2026-06-06T21:58:36Z"}]},
             {"provider":"cerah","name":"Cerah","icon":"file:sun.webp","plan":"Lite","user":"raka","windows":[],"error":"HTTP 403: user is not authorized to read usage"},
             {"provider":"langit","name":"Langit","windows":[]}]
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
            {"providers":[{"id":"awan","name":"Awan","icon":"cloud","models":[
              {"id":"embun-2","name":"Embun 2","on":true,"context":200000},
              {"id":"embun-mini","name":"Embun Mini","on":true,"context":128000},
              {"id":"embun-1","name":"Embun 1","on":false,"context":64000}]},
              {"id":"cerah","name":"Cerah","icon":"file:sun.webp","models":[{"id":"pagi-mini","name":"Pagi Mini","on":true}]},
              {"id":"langit","name":"Langit","off":true,"models":[]}]}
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
        [{"id":"b","provider":"langit","name":"Langit","icon":"file:sun.webp","kind":"account","who":"Raka","model":"senja-1","known":true,"used":94},
         {"id":"a","provider":"awan","name":"Awan","icon":"cloud","kind":"account","who":"Kirana","model":"embun-2","known":true,"used":34},
         {"id":"c","provider":"cerah","name":"Cerah","kind":"account","who":"Dewi","model":"pagi-mini","known":true,"used":57},
         {"id":"d","provider":"cerah","name":"Cerah","kind":"account","who":"Bima","model":"pagi-mini","known":true,"used":12}]
        """#
        return #"""
        {"mine":true,"seq":52,"now":"2026-06-05T08:15:28Z","totals":{"requests":248,"rerouted":12,"errors":3},"routes":[
          {"id":1,"time":"2026-06-05T08:10:15Z","agent":"Editor","model":"pagi-mini","done":true,"ms":410,"canceled":true,"status":499},
          {"id":2,"time":"2026-06-05T08:12:15Z","agent":"Editor","group":{"name":"Menulis","routing":"order"},
           "done":true,"ms":2060,"status":200,"served":"embun-2","order":\#(order),
           "tries":[{"id":"b","done":true,"status":429},{"id":"a","done":true,"status":200}]},
          {"id":3,"time":"2026-06-05T08:13:05Z","agent":"Chatbot","callerKeyName":"Kantor","group":{"name":"Ringkas","routing":"smart"},
           "done":true,"ms":680,"status":200,"served":"pagi-mini","order":\#(order),"tries":[{"id":"c","done":true,"status":200}]},
          {"id":4,"time":"2026-06-05T08:14:10Z","agent":"Terminal","callerKeyName":"Rumah","clientName":"Laptop","group":{"name":"Riset","routing":"order"},
           "done":true,"ms":550,"status":503,"order":\#(order),
           "tries":[{"id":"b","done":true,"status":429,"ms":180},{"id":"a","done":true,"status":503,"ms":357}]},
          {"id":5,"seq":52,"time":"2026-06-05T08:15:26Z","clientName":"Tablet","callerKeyName":"Kantor","agent":"Chatbot","model":"group/cepat",
           "group":{"name":"Cepat","routing":"smart"},"order":\#(order),\#(latest)}]}
        """#
    }
}

final class ScreenshotTests: XCTestCase {
    @MainActor private func waitForLogos(in window: UIWindow) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        while clock.now < deadline {
            let image = renderer.image { _ in _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let pixels = try rgbaPixels(image, width: Int(window.bounds.width / 2), height: Int(window.bounds.height / 2))
            // Both fixture colors must be on screen, including the asynchronously rasterized cloud.
            var cloud = 0, sun = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let r = pixels[i], g = pixels[i + 1], b = pixels[i + 2]
                if (100...124).contains(r), (26...50).contains(g), b > 220 { cloud += 1 }
                if r > 240, (75...120).contains(g), b < 16 { sun += 1 }
                if cloud >= 5 && sun >= 5 { return }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Timed out waiting for the cloud and sun logos")
    }

    @MainActor private func withWindow<Content: View>(
        waitingFor path: String?, dark: Bool = false, hidden: Bool = false,
        fallback: Bool = false, size: DynamicTypeSize = .large, height: CGFloat? = nil, logos: Bool = false,
        view: @MainActor (MagpieAPI) async throws -> Content,
        inspect: @MainActor (UIWindow) async throws -> Void
    ) async throws {
        let domain = "screenshots.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName:domain))
        defer { defaults.removePersistentDomain(forName:domain) }
        defaults.set(hidden,forKey:MRAccounts.hideKey)
        defaults.set(true,forKey:"remote.routingHintSeen")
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
        let frame = height.map { CGRect(x:0,y:0,width:375,height:$0) } ?? scene.coordinateSpace.bounds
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
        if logos {
            try await waitForLogos(in: window)
        } else {
            // The routing threads take 1.1 s to draw in.
            try await Task.sleep(for:.milliseconds(1500))
        }
        window.layoutIfNeeded()
        XCTAssertEqual(window.bounds.size,frame.size)
        try await inspect(window)
        await connection.disconnect()
    }

    @MainActor private func attach(_ window: UIWindow, name: String) {
        let png = UIGraphicsImageRenderer(size:window.bounds.size).pngData { _ in
            XCTAssertTrue(window.drawHierarchy(in:window.bounds,afterScreenUpdates:true))
        }
        XCTAssertGreaterThan(png.count,10_000)
        let attachment = XCTAttachment(data:png,uniformTypeIdentifier:"public.png")
        attachment.name = name + ".png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func capture<Content: View>(
        _ name: String, waitingFor path: String? = nil, dark: Bool = false, hidden: Bool = false,
        fallback: Bool = false, size: DynamicTypeSize = .large, frames: Int = 1, height: CGFloat = 812, logos: Bool = false,
        view: @MainActor (MagpieAPI) async throws -> Content
    ) async throws {
        try await withWindow(waitingFor:path,dark:dark,hidden:hidden,fallback:fallback,size:size,height:height,logos:logos,view:view) { window in
            for index in 1...frames {
                attach(window,name:name + (index == 1 ? "" : "-\(index)"))
                if index < frames { try await Task.sleep(for:.milliseconds(60)) }
            }
        }
    }

    @MainActor private func checkDockEnd(_ window: UIWindow, page: String) async throws -> UICollectionView {
        // Hit testing picks the visible List even when other tabs retain their stacks.
        var view = window.hitTest(CGPoint(x:window.bounds.midX,y:window.bounds.midY),with:nil)
        while let current = view, !(current is UICollectionView) { view = current.superview }
        let list = try XCTUnwrap(view as? UICollectionView)
        func endOffset() -> CGFloat {
            list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
        }
        // Newly visible self-sizing rows can change the final offset.
        for _ in 0..<5 {
            list.setContentOffset(CGPoint(x:list.contentOffset.x,y:endOffset()),animated:false)
            try await Task.sleep(for:.milliseconds(100))
            window.layoutIfNeeded()
            if abs(list.contentOffset.y - endOffset()) <= 0.5 { break }
        }
        XCTAssertGreaterThan(endOffset(),-list.adjustedContentInset.top)
        XCTAssertEqual(list.contentOffset.y,endOffset(),accuracy:0.5)
        // Regular-height MRDock with the tip dismissed has 48 pt buttons and 6 pt vertical padding.
        let dockTop = window.bounds.maxY - window.safeAreaInsets.bottom - (48 + 2 * 6)
        let contentEnd = list.convert(CGPoint(x:0,y:list.contentSize.height),to:window).y
        XCTAssertLessThanOrEqual(contentEnd,dockTop + 0.5,page)
        XCTAssertLessThanOrEqual(list.convert(list.bounds,to:window).maxY,dockTop + 0.5,page)
        attach(window,name:"Dock-End-" + page)
        return list
    }

    @MainActor func testDockEnd() async throws {
        try await withWindow(waitingFor:"/api/usage",size:.accessibility1,view:{ _ in
            MRRootShell().environment(\.horizontalSizeClass,.compact).environment(\.verticalSizeClass,.regular)
        }) { window in
            XCTAssertGreaterThan(window.safeAreaInsets.bottom,0)
            let overview = try await checkDockEnd(window,page:"Overview")
            // The last Explore row is the real Provider quotas NavigationLink.
            let link = try XCTUnwrap(overview.indexPathsForVisibleItems.max())
            let delegate = try XCTUnwrap(overview.delegate)
            let loaded = expectation(forNotification:ScreenshotConsole.loaded("/api/usage/quotas"),object:nil)
            if delegate.collectionView?(overview,shouldSelectItemAt:link) != false {
                overview.selectItem(at:link,animated:false,scrollPosition:[])
                delegate.collectionView?(overview,didSelectItemAt:link)
            }
            if delegate.collectionView?(overview,canPerformPrimaryActionForItemAt:link) != false {
                delegate.collectionView?(overview,performPrimaryActionForItemAt:link)
            }
            await fulfillment(of:[loaded],timeout:6)
            try await Task.sleep(for:.milliseconds(1500))
            window.layoutIfNeeded()
            let quotas = try await checkDockEnd(window,page:"Quotas")
            XCTAssertFalse(quotas === overview)
        }
    }

    @MainActor private func routing(_ name: String, dark: Bool = false, hidden: Bool = false,
                                    fallback: Bool = false, size: DynamicTypeSize = .large, frames: Int = 1, height: CGFloat = 812) async throws {
        try await capture(name,waitingFor:"/api/gateway/trace",dark:dark,hidden:hidden,fallback:fallback,size:size,frames:frames,height:height) { api in
            let snapshot = try await RoutingSnapshot.load(api)
            let hero = try XCTUnwrap(snapshot.featured)
            XCTAssertEqual(hero.phase,fallback ? .active : .finished)
            XCTAssertEqual(hero.failedAttemptCount,fallback ? 1 : 0)
            XCTAssertEqual(hero.outcomes.last?.destination(hidden:hidden),hidden ? "Awan (K•••a)" : "Awan (Kirana)")
            XCTAssertEqual(hero.destinations(all:false).count,3)
            return NavigationStack { RoutingView() }
        }
    }

    @MainActor func testRoutingDark() async throws { try await routing("Routing-dark",dark:true) }
    @MainActor func testRoutingLight() async throws { try await routing("Routing-light") }
    @MainActor func testRoutingHistoryLight() async throws { try await routing("Routing-history-light",height:1800) }
    @MainActor func testRoutingHistoryDark() async throws { try await routing("Routing-history-dark",dark:true,height:1800) }
    @MainActor func testRoutingHistoryHidden() async throws { try await routing("Routing-history-hidden",hidden:true,height:1800) }
    @MainActor func testRoutingFallback() async throws { try await routing("Routing-fallback",fallback:true) }
    /// Consecutive frames, to look at the motion itself.
    @MainActor func testRoutingMotion() async throws { try await routing("Routing-motion",dark:true,fallback:true,frames:12) }
    @MainActor func testRoutingHidden() async throws { try await routing("Routing-hidden",hidden:true,fallback:true) }
    @MainActor func testRoutingAccessibility() async throws { try await routing("Routing-accessibility",size:.accessibility2) }

    @MainActor func testMotionFrames() async throws {
        let samples: [(String,Double,Bool,DynamicTypeSize)] = [
            ("Motion-request-light",0.72,false,.large),
            ("Motion-request-dark",0.555,true,.large),
            ("Motion-reply-light",1.92,false,.large),
            ("Motion-reply-dark",1.755,true,.large),
            ("Motion-reply-vertical",1.755,false,.accessibility2),
            ("Motion-rest",2.5,false,.large)
        ]
        for (name,time,dark,size) in samples {
            try await capture(name,dark:dark,size:size) { api in
                let snapshot = try await RoutingSnapshot.load(api)
                let route = try XCTUnwrap(snapshot.featured)
                var motion = RoutingMotion()
                motion.observe(.init(route),at:0)
                let frame = motion.frame(at:time)
                XCTAssertEqual(frame?.direction,time < 1.2 ? .request : time < 2.4 ? .reply : nil)
                return RoutingPathFrame(route:route,fresh:true,hidden:false,still:frame)
                    .padding(16).routingSurface().padding(16)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                    .background(MRTheme.canvas)
            }
        }
    }

    @MainActor func testFailedDetail() async throws {
        try await capture("Routing-failed-detail") { api in
            let snapshot = try await RoutingSnapshot.load(api)
            let failed = try XCTUnwrap(snapshot.routes.first { $0.phase == .failed })
            XCTAssertEqual(failed.outcomes.map(\.http),[429,503])
            return RoutingDetail(route:failed,feed:.live)
        }
    }

    @MainActor func testOverview() async throws {
        try await capture("Overview",waitingFor:"/api/usage",height:1500) { api in
            let raw = try await api.get("/api/usage")
            let summary = try PoolSummary(raw)
            XCTAssertEqual(summary.calls,248)
            XCTAssertEqual(summary.busiest.first?.name,"embun-2")
            return NavigationStack { DashboardView() }
        }
    }

    @MainActor func testQuotas() async throws {
        try await capture("Quotas",waitingFor:"/api/usage/quotas",height:1200,logos:true) { _ in NavigationStack { PoolQuotaView() } }
    }

    @MainActor func testProviders() async throws {
        for dark in [false, true] {
            try await capture(dark ? "Providers-dark" : "Providers-light", waitingFor: "/api/providers", dark: dark, logos: true) { api in
                NavigationStack { ManageListView(area: .providers, api: api) }
            }
        }
    }

    @MainActor func testManage() async throws {
        try await capture("Manage") { _ in NavigationStack { ManageView() } }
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
