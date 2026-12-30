import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Shows the bundled web app from sightline://app/, so it works offline and never contacts a server.
final class WebHost: NSObject, ObservableObject, WKURLSchemeHandler, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    var open3D: () -> Void = {}
    private(set) lazy var view: WKWebView = {
        let c = WKWebViewConfiguration()
        c.setURLSchemeHandler(self, forURLScheme: "sightline")
        c.allowsInlineMediaPlayback = true; c.mediaTypesRequiringUserActionForPlayback = []
        c.userContentController.add(self, name: "sightline")
        let v = WKWebView(frame: .zero, configuration: c)
        v.uiDelegate = self; v.navigationDelegate = self
        v.isOpaque = false; v.backgroundColor = .clear; v.scrollView.contentInsetAdjustmentBehavior = .never; v.scrollView.bounces = false
        #if DEBUG
        v.isInspectable = true
        #endif
        v.load(URLRequest(url: URL(string: "sightline://app/index.html")!))
        return v
    }()

    func camera(_ on: Bool) { view.evaluateJavaScript("window.sightlineCamera?.(\(on))") }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { if m.body as? String == "3d" { open3D() } }

    func webView(_ w: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let root = Bundle.main.resourceURL?.appending(path: "web").standardizedFileURL else { return }
        var path = url.path; if path.isEmpty || path == "/" { path = "/index.html" }
        let file = root.appending(path: path).standardizedFileURL
        let known = ["js": "text/javascript", "mjs": "text/javascript", "wasm": "application/wasm", "webmanifest": "application/manifest+json", "webp": "image/webp"]
        guard file.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            task.didReceive(HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!); task.didFinish(); return
        }
        let type = known[file.pathExtension] ?? UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-cache",
            "Cross-Origin-Opener-Policy": "same-origin", "Cross-Origin-Embedder-Policy": "require-corp", "Cross-Origin-Resource-Policy": "same-origin"])!)
        task.didReceive(data); task.didFinish()
    }
    func webView(_ w: WKWebView, stop task: WKURLSchemeTask) {}

    func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(o.protocol == "sightline" ? .grant : .deny)          // iOS still asks once for the app itself
    }
    func webView(_ w: WKWebView, requestDeviceOrientationAndMotionPermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(o.protocol == "sightline" ? .grant : .deny)
    }
    // Outside links open in Safari, never inside the app.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = a.request.url, ["http", "https"].contains(u.scheme) else { return decisionHandler(.allow) }
        if a.navigationType == .linkActivated { UIApplication.shared.open(u) }
        decisionHandler(.cancel)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url, ["http", "https"].contains(u.scheme) { UIApplication.shared.open(u) }
        return nil
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }   // iOS drops it when memory is short
    private func ask(_ text: String, cancel: Bool, _ done: @escaping (Bool) -> Void) {
        guard let top = view.window?.rootViewController else { return done(false) }
        let a = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        if cancel { a.addAction(.init(title: "Cancel", style: .cancel) { _ in done(false) }) }
        a.addAction(.init(title: "OK", style: .default) { _ in done(true) })
        top.present(a, animated: true)
    }
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) { ask(m, cancel: false) { _ in completionHandler() } }
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) { ask(m, cancel: true, completionHandler) }
}

struct WebScreen: UIViewRepresentable {
    let host: WebHost
    func makeUIView(context: Context) -> WKWebView { host.view }
    func updateUIView(_ v: WKWebView, context: Context) {}
}
