import UIKit
import WebKit

enum ProviderIcon {
    private static let png: Set<String> = [
        "aigocode", "crush", "zcode", "alma", "hanako", "cindy", "lody", "typesafe", "atomcode",
        "snow", "mlx-serve", "gpustack", "mothx", "zoo-code", "kimi-code-desktop", "catpaw",
        "openbot", "avibe", "kun", "nowledge-mem", "orca", "pi-desktop", "popagent", "hindsight", "copilot-app"
    ]

    static func route(_ icon: String?) -> String? {
        guard let icon, icon != "generic" else { return nil }
        if icon.hasPrefix("file:") {
            let name = icon.dropFirst("file:".count)
            return MagpieAPI.isRouteSegment(name) ? "/api/icons/\(name)" : nil
        }
        guard MagpieAPI.isRouteSegment(icon[...]) else { return nil }
        return "/icons/" + icon + (png.contains(icon) ? ".png" : ".svg")
    }

    static func decode(_ data: Data, mime: String) async -> UIImage? {
        if mime == "image/svg+xml" { return await SVGRenderer.shared.render(data) }
        guard let image = UIImage(data: data) else { return nil }
        let size = CGSize(width: 96, height: 96)
        if image.size.width <= size.width && image.size.height <= size.height { return image }
        return image.preparingThumbnail(of: size)
    }
}

@MainActor
private final class SVGRenderer: NSObject, WKNavigationDelegate {
    static let shared = SVGRenderer()

    private struct Job {
        let data: Data
        let result: CheckedContinuation<UIImage?, Never>
        let timeout: Task<Void, Never>
    }
    private var jobs: [UUID: Job] = [:]
    private var page: WKWebView?
    private var ready = false

    func render(_ data: Data) async -> UIImage? {
        if page == nil {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 96, height: 96), configuration: config)
            page = view
            view.navigationDelegate = self
            view.loadHTMLString("""
                <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:">
                """, baseURL: nil)
        }
        let id = UUID()
        return await withCheckedContinuation { result in
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                finish(id, image: nil)
                if jobs.isEmpty { reset() }
            }
            jobs[id] = Job(data: data, result: result, timeout: timeout)
            if ready { draw(id) }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard page === webView else { return }
        ready = true
        for id in jobs.keys { draw(id) }
    }

    private func draw(_ id: UUID) {
        guard let job = jobs[id] else { return }
        page?.callAsyncJavaScript("""
            const size = 96;
            const image = new Image(size, size);
            const loaded = await new Promise(resolve => {
                image.onload = () => resolve(true);
                image.onerror = () => resolve(false);
                image.src = 'data:image/svg+xml;base64,' + source;
            });
            if (!loaded) return null;
            const canvas = document.createElement('canvas');
            canvas.width = canvas.height = size;
            const w = image.naturalWidth || size, h = image.naturalHeight || size;
            const scale = size / Math.max(w, h);
            const width = w * scale, height = h * scale;
            const context = canvas.getContext('2d');
            context.drawImage(image, (size-width)/2, (size-height)/2, width, height);
            if (!context.getImageData(0, 0, size, size).data.some(byte => byte !== 0)) return null;
            return canvas.toDataURL('image/png');
            """, arguments: ["source": job.data.base64EncodedString()], in: nil, in: .defaultClient) { [weak self] result in
            let prefix = "data:image/png;base64,"
            guard case let .success(value) = result, let url = value as? String, url.hasPrefix(prefix),
                  let png = Data(base64Encoded: String(url.dropFirst(prefix.count))) else {
                self?.finish(id, image: nil)
                return
            }
            self?.finish(id, image: UIImage(data: png))
        }
    }

    private func finish(_ id: UUID, image: UIImage?) {
        guard let job = jobs.removeValue(forKey: id) else { return }
        job.timeout.cancel()
        job.result.resume(returning: image)
    }

    private func reset() {
        page?.navigationDelegate = nil
        page = nil
        ready = false
        for id in jobs.keys { finish(id, image: nil) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if page === webView { reset() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if page === webView { reset() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if page === webView { reset() }
    }
}
