import AppKit
import QuickFilesCore

/// One browsing column: tabs, path bar, file list and status line.
final class PaneViewController: NSViewController {
    private struct Tab {
        var history: NavigationHistory
        /// Names last selected in each folder, by path.
        var selections: [String: [String]] = [:]
        var selection: [String] {
            get { selections[history.current.path] ?? [] }
            set { selections[history.current.path] = newValue }
        }
        var scrollOffset: CGFloat?
    }

    var onActivate: () -> Void = {}
    var onChange: () -> Void = {}
    var onSelectionChange: () -> Void = {}
    var onSwitchPane: () -> Void = {}
    var onQuickLook: () -> Void = {}

    let list = FileListViewController()
    let pathBar = PathBarView()
    private let tabBar = TabBarView()
    private let statusLabel = NSTextField(labelWithString: "")
    private lazy var cancelButton = NSButton.symbol("xmark.circle", "取消操作（esc）", target: self, action: #selector(cancelFileOperation))

    private var tabs: [Tab]
    private var activeTab: Int
    private var watcher: FolderWatcher?
    private var loadGeneration = 0
    private var observers: [NSObjectProtocol] = []
    private let queue = DispatchQueue(label: "QuickFiles.listing", qos: .userInitiated, attributes: .concurrent)

    var showHidden = false {
        didSet { if showHidden != oldValue, isViewLoaded { reload() } }
    }

    init(session: Session.Pane) {
        tabs = session.tabs.map {
            Tab(history: NavigationHistory(FileSystem.nearestExistingFolder(URL(fileURLWithPath: $0, isDirectory: true))))
        }
        activeTab = min(max(session.activeTab, 0), tabs.count - 1)
        super.init(nibName: nil, bundle: nil)
        if let sort = session.sort { list.sortOrder = sort }
    }

    required init?(coder: NSCoder) { fatalError() }

    var folder: URL { tabs[activeTab].history.current }
    var canGoBack: Bool { tabs[activeTab].history.canGoBack }
    var canGoForward: Bool { tabs[activeTab].history.canGoForward }
    /// Empty while another folder is loading, so that actions never hit files of the folder just left.
    var selectedItems: [FileItem] { list.folder.path == folder.path ? list.selectedItems : [] }
    var tabCount: Int { tabs.count }
    var session: Session.Pane { Session.Pane(tabs: tabs.map(\.history.current.path), activeTab: activeTab, sort: list.sortOrder) }

    override func loadView() {
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let status = NSStackView()
        status.setViews([statusLabel, cancelButton], in: .center)
        status.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        status.heightAnchor.constraint(equalToConstant: 28).isActive = true

        addChild(list)
        let stack = NSStackView(views: [tabBar, pathBar, list.view, status])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        for child in stack.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        list.view.setContentHuggingPriority(.init(1), for: .vertical)
        stack.setHuggingPriority(.init(1), for: .horizontal)
        // The window's toolbar floats over its content, so keep clear of it.
        let container = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        // The split item's minimum counts the part under the sidebar. Beats dragging the divider, not resizing the window.
        let minimumWidth = stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 220)
        minimumWidth.priority = .init(495)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            minimumWidth,
        ])
        view = container

        connect()
        folderChanged(selecting: [])
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func connect() {
        tabBar.onSelect = { [weak self] in self?.selectTab($0) }
        tabBar.onClose = { [weak self] in self?.closeTab($0) }
        tabBar.onDrop = { [weak self] in self?.drop($0, into: $1, $2) }
        tabBar.onNew = { [weak self] in self.map { $0.openTab($0.folder) } }

        pathBar.onFocus = { [weak self] in self?.onActivate() }
        pathBar.onUp = { [weak self] in self?.goUp() }
        pathBar.onFinish = { [weak self] in self?.focusList() }
        pathBar.showHidden = { [weak self] in self?.showHidden == true }
        pathBar.onToggleFavorite = { [weak self] in self?.toggleFavorite() }
        pathBar.onGo = { [weak self] destination in
            switch destination {
            case .folder(let url): self?.navigate(to: url)
            case .file(let url): self?.navigate(to: url.deletingLastPathComponent(), selecting: [url.lastPathComponent])
            }
            self?.focusList()
        }

        list.onFocus = { [weak self] in self?.onActivate() }
        list.onUp = { [weak self] in self?.goUp() }
        list.onSwitchPane = { [weak self] in self?.onSwitchPane() }
        list.onQuickLook = { [weak self] in self?.onQuickLook() }
        list.onOpen = { [weak self] in self?.open($0, inNewTab: $1) }
        list.onSelectionChange = { [weak self] in
            self?.updateStatus()
            self?.onSelectionChange()
        }
        list.onRename = { [weak self] item, name, next in
            guard let self else { return }
            let rename = {
                OperationRunner.shared.perform("重命名“\(item.name)”", status: "正在重命名…", in: self.view.window, work: { operations, _ in
                    try operations.rename(item.url, to: name)
                }, completion: { [weak self] result in
                    guard let self else { return }
                    let isStillHere = self.folder.path == item.url.deletingLastPathComponent().path
                    if let next, isStillHere, !result.results.isEmpty {
                        self.reload(selecting: [next.url]) { $0.renameSelected() }
                    } else {
                        self.reload(selecting: result.results)
                    }
                })
            }
            let willVanish = name.hasPrefix(".") && !item.isHidden && !self.showHidden && (try? FileNaming.validate(name)) != nil
            willVanish ? OperationRunner.shared.confirmHiding(name, in: self.view.window, then: rename) : rename()
        }
        list.onSort = { [weak self] in self?.onChange() }
        list.acceptsDrops = { [weak self] in self.map { $0.list.folder.path == $0.folder.path } ?? false }
        list.onDrop = { [weak self] in self?.drop($0, into: $1, $2) }

        observers = [
            NotificationCenter.default.addObserver(forName: FolderStore.didChange, object: nil, queue: .main) { [weak self] _ in
                self?.updatePathBar()
            },
            NotificationCenter.default.addObserver(forName: OperationRunner.didChange, object: nil, queue: .main) { [weak self] _ in
                self?.updateStatus()
            },
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.reload() },
        ]
    }

    private func drop(_ sources: [URL], into target: URL, _ kind: TransferKind) {
        OperationRunner.shared.transfer(sources, into: target, kind: kind, in: view.window) { [weak self] result in
            self?.reload(selecting: result.results)
        }
    }

    func focusList() { view.window?.makeFirstResponder(list.table) }

    // MARK: Navigation

    func navigate(to url: URL, selecting names: [String] = []) {
        guard FileSystem.isDirectory(url) else {
            return OperationRunner.shared.showAlert("找不到这个文件夹。", url.path, in: view.window)
        }
        AppDelegate.folders.noteVisit(url)
        if url.path == folder.path, names.isEmpty { return reload() }
        rememberSelection()
        tabs[activeTab].history.visit(url)
        folderChanged(selecting: names)
    }

    func goUp() {
        guard folder.path != "/" else { return NSSound.beep() }
        navigate(to: folder.deletingLastPathComponent(), selecting: [folder.lastPathComponent])
    }

    func goBack() { travel { $0.goBack(where: FileSystem.isDirectory) } }
    func goForward() { travel { $0.goForward(where: FileSystem.isDirectory) } }

    private func travel(_ step: (inout NavigationHistory) -> Void) {
        let previous = folder
        rememberSelection()
        step(&tabs[activeTab].history)
        guard previous.path != folder.path else {
            NSSound.beep()
            return onChange()
        }
        // Without a remembered selection, coming back to a parent selects the folder just left.
        let isParent = previous.deletingLastPathComponent().path == folder.path
        let remembered = tabs[activeTab].selection
        folderChanged(selecting: remembered.isEmpty && isParent ? [previous.lastPathComponent] : remembered)
    }

    func open(_ items: [FileItem], inNewTab: Bool) {
        var folders: [URL] = []
        for item in items {
            if item.isFolder {
                folders.append(item.url)
            } else if let target = folderBehindAlias(item.url) {
                folders.append(target)
            } else if !NSWorkspace.shared.open(item.url) {
                OperationRunner.shared.showAlert("无法打开“\(item.name)”。", "没有可以打开它的应用程序。", in: view.window)
            }
        }
        if folders.count == 1, !inNewTab {
            navigate(to: folders[0])
        } else {
            folders.forEach(openTab)
        }
    }

    private func folderBehindAlias(_ url: URL) -> URL? {
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true,
              let target = try? URL(resolvingAliasFileAt: url, options: .withoutUI),
              FileSystem.isBrowsableFolder(target) else { return nil }
        return target
    }

    func toggleFavorite() {
        let store = AppDelegate.folders
        store.isFavorite(folder) ? store.removeFavorite(folder) : store.addFavorite(folder)
    }

    // MARK: Tabs

    func openTab(_ url: URL) {
        rememberSelection()
        tabs.insert(Tab(history: NavigationHistory(url)), at: activeTab + 1)
        activeTab += 1
        AppDelegate.folders.noteVisit(url)
        folderChanged(selecting: [])
        onActivate()
        focusList()
    }

    func selectTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        if index != activeTab {
            rememberSelection()
            activeTab = index
            folderChanged(selecting: tabs[index].selection, offset: tabs[index].scrollOffset)
        }
        onActivate()
        focusList()
    }

    func cycleTab(by offset: Int) { selectTab((activeTab + offset + tabs.count) % tabs.count) }

    func closeActiveTab() { closeTab(activeTab) }

    private func closeTab(_ index: Int) {
        guard tabs.count > 1 else { return }
        let wasActive = index == activeTab
        tabs.remove(at: index)
        if index < activeTab || activeTab == tabs.count { activeTab -= 1 }
        if wasActive {
            folderChanged(selecting: tabs[activeTab].selection, offset: tabs[activeTab].scrollOffset)
        } else {
            updateTabBar()
            onChange()
        }
        onActivate()
        focusList()
    }

    private func rememberSelection() {
        // Leaving before a folder has loaded keeps the selection remembered for it.
        guard list.folder.path == folder.path, !list.isLoading else { return }
        tabs[activeTab].selection = selectedItems.map(\.name)
        tabs[activeTab].scrollOffset = list.scrollOffset
    }

    // MARK: Loading

    private func folderChanged(selecting names: [String], offset: CGFloat? = nil) {
        tabs[activeTab].selection = names
        tabs[activeTab].scrollOffset = offset
        watcher = FolderWatcher(folder) { [weak self] in self?.scheduleRefresh() }
        updateTabBar()
        updatePathBar()
        load(selection: names, offset: offset)
        onChange()
    }

    /// Refreshes the list, keeping the selection.
    func reload() { load(selection: nil) }

    /// Refreshes the list and selects those of `urls` that are in this folder.
    func reload(selecting urls: [URL], then followUp: ((FileListViewController) -> Void)? = nil) {
        let names = urls.filter { FileSystem.isSameItem($0.deletingLastPathComponent(), folder) || $0.deletingLastPathComponent().path == folder.path }
            .map(\.lastPathComponent)
        load(selection: names.isEmpty ? nil : names) { [weak self] in
            if let self { followUp?(self.list) }
        }
    }

    private struct LoadRequest {
        /// Names to select; nil keeps the selection.
        var selection: [String]?
        /// Where to scroll to; nil scrolls to a given selection.
        var offset: CGFloat?
        var followUp: () -> Void = {}

        mutating func add(_ selection: [String]?, _ offset: CGFloat?, _ followUp: (() -> Void)?) {
            if let selection {
                self.selection = selection
                self.offset = offset
            }
            if let followUp { self.followUp = followUp }
        }
    }

    private struct Load {
        let folder: URL
        let showHidden: Bool
        let started = DispatchTime.now()
        var request: LoadRequest
        /// Set when something changed since this load started, so its result may already be outdated.
        var next: LoadRequest?
    }

    private var activeLoad: Load?
    private var lastLoadTime: TimeInterval = 0
    private var isRefreshScheduled = false

    /// Reloads after an outside change. Folders that are slow to list are refreshed less often.
    private func scheduleRefresh() {
        guard !isRefreshScheduled else { return }
        isRefreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + lastLoadTime) { [weak self] in
            self?.isRefreshScheduled = false
            self?.reload()
        }
    }

    private func load(selection: [String]?, offset: CGFloat? = nil, then followUp: (() -> Void)? = nil) {
        var request = LoadRequest()
        if let active = activeLoad, active.folder.path == folder.path {
            if active.showHidden == showHidden {
                // Let it finish: restarting on every change would never show a large, busy folder.
                var next = active.next ?? LoadRequest()
                next.add(selection, offset, followUp)
                activeLoad?.next = next
                return
            }
            request = active.request
            if let next = active.next { request.add(next.selection, next.offset, next.followUp) }
        }
        request.add(selection, offset, followUp)
        start(request)
    }

    private func start(_ request: LoadRequest) {
        loadGeneration += 1
        let generation = loadGeneration, folder = folder, showHidden = showHidden, order = list.sortOrder, watcher = watcher
        activeLoad = Load(folder: folder, showHidden: showHidden, request: request)
        if list.folder.path != folder.path {
            // The old folder's files must not stay under the new folder's name.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.loadGeneration == generation, self.activeLoad != nil else { return }
                self.list.show(.loading, in: folder)
            }
        }
        queue.async { [weak self] in
            watcher?.start()
            let result = Result {
                DirectoryLister.sorted(try DirectoryLister.items(in: folder, showHidden: showHidden), by: order)
            }
            DispatchQueue.main.async {
                guard let self, self.loadGeneration == generation else { return }
                self.finishLoading(result, sortedBy: order)
            }
        }
    }

    private func finishLoading(_ result: Result<[FileItem], Error>, sortedBy order: QuickFilesCore.SortOrder) {
        guard let load = activeLoad else { return }
        activeLoad = nil
        let folder = load.folder
        // Capped because the time also covers waiting for the user to answer a privacy prompt.
        lastLoadTime = min(Double(DispatchTime.now().uptimeNanoseconds - load.started.uptimeNanoseconds) / 1e9, 3)
        switch result {
        case .success(let items):
            list.show(items, sortedBy: order, in: folder, selection: load.request.selection, offset: load.request.offset)
            load.request.followUp()
        case .failure(let error):
            if !FileSystem.isDirectory(folder) {
                tabs[activeTab].history.replaceCurrent(with: FileSystem.nearestExistingFolder(folder))
                return folderChanged(selecting: tabs[activeTab].selection)
            }
            let home = FileManager.default.homeDirectoryForCurrentUser
            list.show(AccessProblem(error, folder: folder, home: home).map { .access($0) } ?? .other(error.localizedDescription), in: folder)
        }
        if let next = load.next { start(next) }
    }

    // MARK: Display

    private func updateTabBar() {
        tabBar.update(folders: tabs.map(\.history.current), selected: activeTab)
    }

    private func updatePathBar() {
        pathBar.update(folder: folder, isFavorite: AppDelegate.folders.isFavorite(folder))
    }

    private func updateStatus() {
        let runner = OperationRunner.shared
        cancelButton.isHidden = runner.status == nil
        if let status = runner.status {
            statusLabel.stringValue = status
            return
        }
        let selected = list.selectedItems
        var parts = [selected.isEmpty ? "\(list.items.count) 项" : "已选择 \(selected.count) 项  ·  共 \(list.items.count) 项"]
        let sizes = selected.compactMap(\.size)
        if !sizes.isEmpty {
            parts.append(ByteCountFormatter.string(fromByteCount: sizes.reduce(0, +), countStyle: .file))
        }
        if selected.isEmpty,
           let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity {
            parts.append("可用空间 \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file))")
        }
        statusLabel.stringValue = parts.joined(separator: "  ·  ")
    }

    @objc private func cancelFileOperation() { OperationRunner.shared.cancel() }
}
