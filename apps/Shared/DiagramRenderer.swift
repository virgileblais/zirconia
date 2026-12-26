import WebKit
import ZirconiaCore
import ZirconiaEditor

#if os(macOS)
    import AppKit
    typealias DiagramImage = NSImage
#else
    import UIKit
    typealias DiagramImage = UIImage
#endif

/// One offscreen, offline WebKit process performs layout and rasterization on
/// demand. The editor only hosts raster images, including during scrolling.
final class DiagramRenderer: NSObject, WKNavigationDelegate {
    static let shared = DiagramRenderer()
    typealias Completion = (Result<DiagramImage, Error>) -> Void
    private struct Request {
        let id: UUID
        let source: String
        let dark: Bool
        let complete: Completion
        var key: NSString { (dark ? "D" + source : "L" + source) as NSString }
    }
    private let cache = NSCache<NSString, DiagramImage>()
    private var pending: [Request] = []
    private var active: Request?
    private var browser: WKWebView?
    private var ready = false
    private var script = ""
    private var timeout: DispatchWorkItem?
    private var idle: DispatchWorkItem?
    private override init() {
        super.init()
        cache.countLimit = 24
        cache.totalCostLimit = 32 * 1024 * 1024
    }
    func request(_ id: UUID, source: String, dark: Bool, complete: @escaping Completion) {
        precondition(Thread.isMainThread)
        idle?.cancel()
        pending.append(Request(id: id, source: source, dark: dark, complete: complete))
        DispatchQueue.main.async { self.advance() }
    }
    func cancel(_ id: UUID) { pending.removeAll { $0.id == id } }
    private func advance() {
        guard active == nil else { return }
        guard !pending.isEmpty else {
            let work = DispatchWorkItem { [weak self] in self?.reset() }
            idle?.cancel()
            idle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: work)
            return
        }
        let job = pending.removeFirst()
        active = job
        if let image = cache.object(forKey: job.key) {
            finish(.success(image))
            return
        }
        if job.source.utf8.count > 100_000 {
            finish(.failure(AppError("Diagram exceeds the 100 KB preview limit. Edit its source to shorten it.")))
            return
        }
        let timer = DispatchWorkItem { [weak self] in
            guard self?.active?.id == job.id else { return }
            self?.reset()
            self?.finish(.failure(AppError("The diagram took too long to render.")))
        }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timer)
        if ready {
            draw()
            return
        }
        do {
            guard let runtime = Bundle.main.url(forResource: "mermaid.min", withExtension: "js"),
                let program = Bundle.main.url(forResource: "Diagram", withExtension: "js")
            else {
                throw AppError("The Mermaid runtime is missing.")
            }
            script = try String(contentsOf: program, encoding: .utf8)
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            // The isolated world gets only the bundled library. The page has
            // no scripts, no filesystem access, no navigation and no network.
            config.userContentController.addUserScript(
                WKUserScript(
                    source: try String(contentsOf: runtime, encoding: .utf8),
                    injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 600), configuration: config)
            browser = web
            web.navigationDelegate = self
            web.loadHTMLString(
                """
                <!doctype html><meta charset="utf-8">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:">
                <body></body>
                """, baseURL: nil)
        } catch { finish(.failure(error)) }
    }
    private func draw() {
        guard let job = active, let web = browser else { return }
        web.callAsyncJavaScript(
            script, arguments: ["source": job.source, "dark": job.dark], in: nil, in: .defaultClient
        ) { [weak self, weak web] result in
            guard let self, web != nil, self.browser === web, self.active?.id == job.id else { return }
            do {
                let output = try result.get() as? [String: Any]
                if let error = output?["error"] as? String { throw AppError(error) }
                guard let value = output?["png"] as? String, let data = Data(base64Encoded: value),
                    let image = DiagramImage(data: data), let width = output?["width"] as? Double,
                    let height = output?["height"] as? Double, let cost = output?["cost"] as? Int
                else {
                    throw AppError("Mermaid could not draw the diagram.")
                }
                #if os(macOS)
                    image.size = NSSize(width: width, height: height)
                #else
                    guard width > 0, height > 0 else { throw AppError("Empty diagram.") }
                #endif
                self.cache.setObject(image, forKey: job.key, cost: cost)
                self.finish(.success(image))
            } catch { self.finish(.failure(error)) }
        }
    }
    private func finish(_ result: Result<DiagramImage, Error>) {
        timeout?.cancel()
        timeout = nil
        let job = active
        active = nil
        job?.complete(result)
        DispatchQueue.main.async { self.advance() }
    }
    private func reset() {
        ready = false
        browser?.navigationDelegate = nil
        browser?.stopLoading()
        browser = nil
    }
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(!ready && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard browser === webView else { return }
        ready = true
        draw()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard browser === webView else { return }
        reset()
        finish(.failure(error))
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        self.webView(webView, didFail: nil, withError: AppError("The diagram renderer stopped."))
    }
}
