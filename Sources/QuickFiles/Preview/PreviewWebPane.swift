import AppKit
import QuickFilesCore

/// Shows one page at a time in a web view, and never the page of an earlier file while the next one loads.
final class PreviewWebPane: NSView {
    var onReveal: (URL) -> Void = { _ in }
    /// Called when a page that had the keyboard focus is taken away.
    var onLoseFocus: () -> Void = {}

    static let failure = "预览没有加载出来\n重新选择这个文件可以再试一次"

    private(set) var webView: PreviewWebView?
    private let cover = PreviewCoverView()
    private let timeLimit: TimeInterval
    private let createWebView: () -> PreviewWebView
    private var shown: Page?
    private var loading: (page: Page, start: Date)?
    private var timers: [Timer] = []

    private struct Page: Equatable {
        let file: URL
        let format: PreviewFormat
    }

    init(timeLimit: TimeInterval = 10, createWebView: @escaping () -> PreviewWebView = { PreviewWebView() }) {
        self.timeLimit = timeLimit
        self.createWebView = createWebView
        super.init(frame: .zero)
        fill(with: cover)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What covers the page, or nil while the page itself is visible.
    var message: String? { cover.isHidden ? nil : cover.text }

    func show(_ file: URL, as format: PreviewFormat) {
        let page = Page(file: file, format: format)
        // A web view that is this late may never answer again, so the next page gets a new one.
        if let loading, Date().timeIntervalSince(loading.start) > 1 { discardWebView() }
        if page != shown { coverPage("") }
        stopTimers()
        loading = (page, Date())
        timers = [
            .scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
                guard let self, !self.cover.isHidden else { return }
                self.cover.text = "正在加载…"
            },
            // A new web view also gets WebKit to replace a helper process that hangs.
            .scheduledTimer(withTimeInterval: timeLimit * 0.3, repeats: false) { [weak self] _ in self?.retry() },
            .scheduledTimer(withTimeInterval: timeLimit, repeats: false) { [weak self] _ in self?.timeLimitReached() },
        ]
        (webView ?? makeWebView()).show(file, as: format)
    }

    /// Gives up on a page that is still loading, once the pane is out of sight.
    func clear() {
        guard loading != nil else { return }
        coverPage("")
        discardWebView()
    }

    private func makeWebView() -> PreviewWebView {
        let view = createWebView()
        view.onReveal = { [weak self] in self?.onReveal($0) }
        view.onShow = { [weak self] in self?.pageAppeared() }
        view.onFail = { [weak self] in self?.pageFailed() }
        webView = view
        fill(with: view, below: cover)
        return view
    }

    private func pageAppeared() {
        guard let page = loading?.page else { return }
        stopTimers()
        loading = nil
        shown = page
        cover.isHidden = true
    }

    private func retry() {
        guard let page = loading?.page, webView?.isLoaded != true else { return }
        removeWebView()
        if page == shown { coverPage("正在加载…") }
        makeWebView().show(page.file, as: page.format)
    }

    /// The page may still turn up later, and then takes the place of the message.
    private func timeLimitReached() {
        // Nothing is drawn while the window is out of sight, so there a loaded page counts as shown.
        if webView?.isLoaded == true, window?.occlusionState.contains(.visible) != true { return pageAppeared() }
        coverPage(Self.failure)
    }

    private func pageFailed() {
        discardWebView()
        coverPage(Self.failure)
    }

    private func coverPage(_ text: String) {
        shown = nil
        cover.text = text
        cover.isHidden = false
    }

    private func discardWebView() {
        stopTimers()
        loading = nil
        shown = nil
        removeWebView()
    }

    private func removeWebView() {
        guard let view = webView else { return }
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: view) == true
        view.onShow = {}
        view.onFail = {}
        view.removeFromSuperview()
        webView = nil
        if hadFocus { onLoseFocus() }
    }

    private func stopTimers() {
        timers.forEach { $0.invalidate() }
        timers = []
    }

    private func fill(with view: NSView, below other: NSView? = nil) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: other == nil ? .above : .below, relativeTo: other)
    }
}

/// Hides whatever is behind it.
private final class PreviewCoverView: PreviewMessageView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        // The dirty area can reach past the view, over the header.
        bounds.fill()
    }
}
