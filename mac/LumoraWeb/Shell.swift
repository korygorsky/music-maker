// The window's web view: hosts the web app, grants it the microphone, plays audio without a click,
// and carries messages between the page and native speech recognition.
import SwiftUI
import WebKit

@MainActor
final class Shell: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    let webView: WKWebView
    let speech = SpeechBridge()
    private let server = LocalServer()
    private var loaded = false
    /// Why the page failed to load, if it did.
    private(set) var loadError: String?
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    init(options: LaunchOptions) {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = [] // the music starts from a typed or spoken request too
        config.preferences.isElementFullscreenEnabled = true // F: fullscreen for the projector
        // Keep the page running when the window is hidden or behind others: the loop must keep playing.
        config.preferences.inactiveSchedulingPolicy = .none
        if let url = Bundle.main.url(forResource: "SpeechPolyfill", withExtension: "js"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            config.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        webView = WKWebView(frame: .zero, configuration: config)
        webView.isInspectable = true // Safari > Develop > Lumora
        webView.setValue(false, forKey: "drawsBackground") // no white flash before the page paints
        super.init()
        config.userContentController.add(self, name: SpeechBridge.messageName)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        speech.post = { [weak self] script in self?.webView.evaluateJavaScript(script) }
        switch options.source {
        case .devServer(let url):
            webView.load(URLRequest(url: url))
        case .bundled:
            Task { [server, webView] in
                do { webView.load(URLRequest(url: try await server.start())) } catch {
                    webView.loadHTMLString("<p style='color:#ccc;font:16px system-ui'>Lumora couldn't start: \(error)</p>", baseURL: nil)
                }
            }
        }
    }

    /// Runs `body` as the body of an async function in the page and returns what it returns.
    func run(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: arguments, contentWorld: .page)
    }

    /// Clicks an element the way a person would (a real mouse event), which counts as a user gesture.
    func click(_ selector: String) async throws {
        guard let center = try await run(
            "const r = document.querySelector(selector).getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]",
            ["selector": selector]
        ) as? [Double], center.count == 2, let window = webView.window else { return }
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
        let inView = NSPoint(x: center[0], y: webView.isFlipped ? center[1] : webView.bounds.height - center[1])
        let location = webView.convert(inView, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) { window.sendEvent(event) }
        }
    }

    func waitForLoad() async {
        if !loaded { await withCheckedContinuation { loadWaiters.append($0) } }
    }

    /// Waits (up to 5 s) until the page counts as visible: WebKit won't start audio in a hidden page.
    func waitUntilVisible() async {
        for _ in 0..<50 {
            if (try? await run("return document.visibilityState")) as? String == "visible" { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading(error: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finishLoading(error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finishLoading(error: error)
    }

    private func finishLoading(error: (any Error)?) {
        loaded = true
        loadError = error.map { "\($0.localizedDescription) (\(($0 as NSError).code))" }
        loadWaiters.forEach { $0.resume() }
        loadWaiters = []
    }

    // MARK: WKUIDelegate

    /// The page asks for the mic (getUserMedia): it's our own page, so yes. macOS still asks the person once.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    // MARK: WKScriptMessageHandler

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        speech.handle(message.body)
    }
}

struct WebShellView: NSViewRepresentable {
    let shell: Shell
    func makeNSView(context: Context) -> WKWebView { shell.webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
