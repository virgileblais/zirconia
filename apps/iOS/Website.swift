import SwiftUI
import WebKit

struct Website: View {
    let url: URL
    @State private var load = false
    @State private var message: String?
    var body: some View {
        Group {
            if load {
                Browser(url: url) { reason in
                    message = reason
                    load = false
                }
            } else {
                VStack(spacing: 10) {
                    Label(url.host ?? "Web preview", systemImage: "globe").font(.headline).lineLimit(1)
                    Text(message ?? "This preview connects to an external site.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(3)
                    Button(message == nil ? "Load Website" : "Retry") { load = true }
                        .buttonStyle(.glass).accessibilityIdentifier("web.load")
                }.padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .subtle))
            }
        }
    }
}

// Reading a note never requests remote content. A user-initiated preview
// has its own ephemeral session and cannot launch another URL scheme.
private struct Browser: UIViewRepresentable {
    let url: URL
    let failed: (String) -> Void
    final class Policy: NSObject, WKNavigationDelegate {
        let failed: (String) -> Void
        init(_ failed: @escaping (String) -> Void) { self.failed = failed }
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let scheme = action.request.url?.scheme?.lowercased() ?? ""
            decisionHandler(["https", "http", "about"].contains(scheme) ? .allow : .cancel)
        }
        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
        ) {
            if (error as NSError).code != NSURLErrorCancelled { failed(error.localizedDescription) }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed("The web preview closed.") }
    }
    func makeCoordinator() -> Policy { Policy(failed) }
    func makeUIView(context: Context) -> WKWebView {
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        settings.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: settings)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Policy) {
        view.navigationDelegate = nil
        view.stopLoading()
    }
}
