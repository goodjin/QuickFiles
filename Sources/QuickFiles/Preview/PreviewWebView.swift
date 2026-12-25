import QuickFilesCore
import WebKit

/// Renders HTML, Markdown and SVG without running scripts or using the network.
class PreviewWebView: WKWebView, WKNavigationDelegate {
    var onReveal: (URL) -> Void = { _ in }
    /// Called once a page from `show` has loaded and is on screen.
    var onShow: () -> Void = {}
    /// Called when a page cannot be loaded, or its process has quit.
    var onFail: () -> Void = {}

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(PreviewFileServer(), forURLScheme: PreviewPage.scheme)
        super.init(frame: .zero, configuration: configuration)
        navigationDelegate = self
        allowsMagnification = true
        underPageBackgroundColor = .textBackgroundColor
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "preview", encodedContentRuleList: PreviewPage.contentRules
        ) { [weak self] rules, _ in
            guard let self, let rules else { return }
            self.configuration.userContentController.add(rules)
            self.isGuarded = true
            if let page = self.page { self.load(page) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var page: URL?
    /// Nothing is loaded before the network is blocked.
    private var isGuarded = false
    private var navigation: WKNavigation?
    private var hasFinished = false
    var isLoaded: Bool { hasFinished }

    func show(_ file: URL, as format: PreviewFormat) {
        let address = PreviewPage.address(of: file, as: format)
        hasFinished = false
        // Reloading keeps the scroll position.
        if page == address, url?.withoutFragment == address.withoutFragment {
            navigation = reload()
            return
        }
        page = address
        // HTML files expect a page of their own; the app's own pages show the window's tinted background.
        if responds(to: Selector(("_setDrawsBackground:"))) { setValue(format == .html, forKey: "drawsBackground") }
        if isGuarded { load(address) }
    }

    private func load(_ address: URL) {
        navigation = load(URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, navigation === self.navigation else { return }
        hasFinished = true
        // A loaded page is drawn a little later; a snapshot waits for that.
        let corner = WKSnapshotConfiguration()
        corner.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        takeSnapshot(with: corner) { [weak self] _, _ in
            guard let self, navigation === self.navigation else { return }
            self.onShow()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(navigation) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFail() }

    private func failed(_ navigation: WKNavigation?) {
        if let navigation, navigation === self.navigation { onFail() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        let isEmbedded = action.targetFrame?.isMainFrame == false
        if isEmbedded || url.withoutFragment == page?.withoutFragment { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        guard action.navigationType == .linkActivated else { return }
        if let file = PreviewPage.file(at: url) {
            if FileSystem.exists(file) { onReveal(file) }
        } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) {
            NSWorkspace.shared.open(url)
        }
    }
}

private extension URL {
    var withoutFragment: URL? {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: true)
        components?.fragment = nil
        return components?.url
    }
}

private final class PreviewFileServer: NSObject, WKURLSchemeHandler {
    private var running: Set<ObjectIdentifier> = []
    private let queue = DispatchQueue(label: "QuickFiles.preview.files", qos: .userInitiated, attributes: .concurrent)

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let id = ObjectIdentifier(task)
        running.insert(id)
        queue.async {
            let result = Result { try PreviewPage.response(to: url) }
            DispatchQueue.main.async { [self] in
                // Answering a stopped task raises an exception.
                guard running.remove(id) != nil else { return }
                switch result {
                case .success(let response):
                    let headers = [
                        "Content-Type": response.contentType,
                        "Content-Length": "\(response.data.count)",
                        "Content-Security-Policy": PreviewPage.securityPolicy,
                    ]
                    task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
                    task.didReceive(response.data)
                    task.didFinish()
                case .failure(let error):
                    task.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { running.remove(ObjectIdentifier(task)) }
}
