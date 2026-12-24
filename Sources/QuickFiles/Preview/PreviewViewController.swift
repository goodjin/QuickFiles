import AppKit
import Quartz
import QuickFilesCore

/// The pane on the right that shows the selected file, with a switch between rendered and source for formats that have both.
final class PreviewViewController: NSViewController {
    var onLeave: () -> Void = {}
    var onReveal: (URL) -> Void = { _ in }

    private let titleLabel = NSTextField(labelWithString: "")
    private let modeControl = NSSegmentedControl(labels: ["渲染", "源码"], trackingMode: .selectOne, target: nil, action: nil)
    private let notice = NSTextField(labelWithString: "")
    private let noticeBar = NSStackView()
    private let content = NSView()

    private lazy var message = PreviewMessageView()
    private lazy var textView = PreviewTextView()
    private lazy var tableView = PreviewTableView()
    private lazy var jsonView = PreviewJSONView()
    private lazy var webView: PreviewWebView = {
        let view = PreviewWebView()
        view.onReveal = { [weak self] in self?.onReveal($0) }
        return view
    }()
    private var systemView: QLPreviewView?

    private var items: [FileItem] = []
    private var shown: FileItem?
    private var watcher: FileWatcher?
    private var generation = 0
    private var pendingLoad: DispatchWorkItem?
    private let queue = DispatchQueue(label: "QuickFiles.preview", qos: .userInitiated, attributes: .concurrent)

    /// Remembered for all files, so a whole folder can be looked through as source.
    private var showsSource = UserDefaults.standard.bool(forKey: "previewShowsSource")

    /// Off while the pane is hidden, so that it costs nothing.
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            shown = nil
            isActive ? update(immediately: true) : clear()
        }
    }

    override func loadView() {
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        titleLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        modeControl.controlSize = .small
        modeControl.font = .systemFont(ofSize: 11)
        modeControl.target = self
        modeControl.action = #selector(modeClicked)
        modeControl.toolTip = "切换渲染和源码（⌘U）"
        modeControl.setAccessibilityLabel("预览方式")
        let header = NSStackView(views: [titleLabel, modeControl])
        header.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)
        header.heightAnchor.constraint(equalToConstant: 34).isActive = true

        notice.font = .systemFont(ofSize: 11)
        notice.textColor = .secondaryLabelColor
        notice.lineBreakMode = .byTruncatingTail
        notice.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        noticeBar.addArrangedSubview(notice)
        noticeBar.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)
        noticeBar.heightAnchor.constraint(equalToConstant: 24).isActive = true

        let line = NSBox()
        line.boxType = .separator
        let stack = NSStackView(views: [header, line, content, noticeBar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        for child in stack.arrangedSubviews { child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        content.setContentHuggingPriority(.init(1), for: .vertical)
        stack.setHuggingPriority(.init(1), for: .horizontal)
        let container = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        view = container
        clear()
    }

    override func cancelOperation(_ sender: Any?) { onLeave() }

    // MARK: What to show

    static func canSwitchMode(_ items: [FileItem]) -> Bool {
        items.count == 1 && !items[0].isFolder && PreviewFormat(url: items[0].url) != nil
    }

    var isShowingSource: Bool { showsSource }

    func show(_ newItems: [FileItem]) {
        items = newItems
        if isActive { update(immediately: false) }
    }

    func setShowsSource(_ value: Bool) {
        showsSource = value
        UserDefaults.standard.set(value, forKey: "previewShowsSource")
        shown = nil
        if isActive { update(immediately: true) }
    }

    @objc private func modeClicked() { setShowsSource(modeControl.selectedSegment == 1) }

    /// Holding an arrow key only loads the file it stops at.
    private func update(immediately: Bool) {
        guard items.count == 1, let item = items.first else {
            shown = nil
            cancelLoad()
            return display(FilePreview(message: items.isEmpty ? "选择文件即可预览" : "已选择 \(items.count) 项"), of: nil)
        }
        guard item != shown else { return }
        // The same file with other details has been edited.
        let isReload = shown?.url == item.url
        shown = item
        load(item, after: immediately ? 0 : 0.05, keepsPosition: isReload)
    }

    private func load(_ item: FileItem, after delay: TimeInterval, keepsPosition: Bool) {
        cancelLoad()
        let generation = generation, showsSource = showsSource
        let load = DispatchWorkItem { [weak self] in
            let watcher = FileWatcher(item.url) { [weak self] in
                guard let self, self.generation == generation else { return }
                self.load(item, after: 0.3, keepsPosition: true)
            }
            let preview = FilePreview.load(item.url, showsSource: showsSource)
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.watcher = watcher
                self.display(preview, of: item, keepsPosition: keepsPosition)
            }
        }
        pendingLoad = load
        queue.asyncAfter(deadline: .now() + delay, execute: load)
    }

    private func cancelLoad() {
        generation += 1
        pendingLoad?.cancel()
        pendingLoad = nil
        watcher = nil
    }

    private func clear() {
        cancelLoad()
        display(FilePreview(message: ""), of: nil)
    }

    private func display(_ preview: FilePreview, of item: FileItem?, keepsPosition: Bool = false) {
        titleLabel.stringValue = item?.name ?? ""
        titleLabel.toolTip = item?.url.path
        modeControl.isHidden = !Self.canSwitchMode(item.map { [$0] } ?? [])
        modeControl.selectedSegment = showsSource ? 1 : 0
        notice.stringValue = preview.notice ?? ""
        noticeBar.isHidden = preview.notice == nil

        switch preview.content {
        case .message(let text):
            message.show(text)
            place(message)
        case .text(let text):
            textView.show(text, keepsPosition: keepsPosition)
            place(textView)
        case .table(let table):
            tableView.show(table, keepsPosition: keepsPosition)
            place(tableView)
        case .json(let nodes):
            jsonView.show(nodes)
            place(jsonView)
        case .web(let format):
            guard let item else { return }
            webView.show(item.url, as: format)
            place(webView)
        case .quickLook:
            guard let item, let view = systemView ?? QLPreviewView(frame: .zero, style: .compact) else { return }
            systemView = view
            view.shouldCloseWithWindow = false
            if view.previewItem?.previewItemURL == item.url { view.refreshPreviewItem() } else { view.previewItem = item.url as NSURL }
            place(view)
        }
    }

    private func place(_ newView: NSView) {
        guard let old = content.subviews.first, old === newView else {
            let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: content) == true
            content.subviews.forEach { $0.removeFromSuperview() }
            // Stop media and free large contents once they are out of sight.
            if newView !== systemView { systemView?.previewItem = nil }
            if newView !== textView { textView.clear() }
            if newView !== tableView { tableView.clear() }
            if newView !== jsonView { jsonView.clear() }
            newView.frame = content.bounds
            newView.autoresizingMask = [.width, .height]
            content.addSubview(newView)
            if hadFocus { onLeave() }
            return
        }
    }

    func close() {
        cancelLoad()
        systemView?.close()
        systemView = nil
    }
}

private final class PreviewMessageView: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String) { label.stringValue = text }
}
