import QuickFilesCore
import WebKit

/// Renders HTML, Markdown and SVG without running scripts or using the network.
final class PreviewWebView: WKWebView, WKNavigationDelegate {
    var onReveal: (URL) -> Void = { _ in }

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

    func show(_ file: URL, as format: PreviewFormat) {
        let address = PreviewPage.address(of: file, as: format)
        // Reloading keeps the scroll position.
        if page == address, url?.withoutFragment == address.withoutFragment {
            reload()
            return
        }
        page = address
        // HTML files expect a page of their own; the app's own pages show the window's tinted background.
        if responds(to: Selector(("_setDrawsBackground:"))) { setValue(format == .html, forKey: "drawsBackground") }
        if isGuarded { load(address) }
    }

    private func load(_ address: URL) {
        load(URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData))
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
