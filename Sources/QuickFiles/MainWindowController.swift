import AppKit
import Quartz
import QuickFilesCore

final class BrowserWindow: NSWindow {
    private var controller: MainWindowController? { windowController as? MainWindowController }

    // While text is being edited these undo typing, otherwise the last file operation.
    @objc func undo(_ sender: Any?) {
        isEditingText ? textUndoManager?.undo() : controller?.undoFileOperation()
    }

    @objc func redo(_ sender: Any?) {
        isEditingText ? textUndoManager?.redo() : controller?.redoFileOperation()
    }

    var isEditingText: Bool { (firstResponder as? NSText)?.isEditable == true }

    private var textUndoManager: UndoManager? { firstResponder?.undoManager }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let runner = OperationRunner.shared
        switch item.action {
        case #selector(undo(_:)):
            item.title = isEditingText ? "撤销" : "撤销" + (runner.undoTitle ?? "")
            return isEditingText ? textUndoManager?.canUndo == true : runner.undoTitle != nil
        case #selector(redo(_:)):
            item.title = isEditingText ? "重做" : "重做" + (runner.redoTitle ?? "")
            return isEditingText ? textUndoManager?.canRedo == true : runner.redoTitle != nil
        default:
            return super.validateMenuItem(item)
        }
    }
}

final class MainWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (MainWindowController) -> Void = { _ in }

    private let sidebar = SidebarViewController()
    private let split = NSSplitViewController()
    private let paneSplit = NSSplitViewController()
    private let preview = PreviewViewController()
    private lazy var previewItem = NSSplitViewItem(viewController: preview)
    private var previewObservation: NSKeyValueObservation?
    private var panes: [PaneViewController] = []
    private(set) var activePane: PaneViewController!
    private var isClosing = false
    /// The left pane's share of the width beside the sidebar.
    private var paneShare: CGFloat = 0.5
    private var splitObserver: NSObjectProtocol?

    init(session: Session) {
        let window = BrowserWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 640, height: 360)

        sidebar.showHidden = UserDefaults.standard.bool(forKey: "showHidden")
        sidebar.onOpen = { [weak self] url, inNewTab in
            guard let pane = self?.activePane else { return }
            inNewTab ? pane.openTab(url) : pane.navigate(to: url)
            pane.focusList()
        }
        sidebar.onDrop = { [weak self] sources, target, kind in
            guard let self else { return }
            OperationRunner.shared.transfer(sources, into: target, kind: kind, in: self.window) { [weak self] result in
                self?.activePane.reload(selecting: result.results)
                self?.sidebar.refreshExpanded()
            }
        }
        sidebar.onNewFolder = { [weak self] folder in self?.createFolderInSidebar(folder) }
        sidebar.onTrash = { [weak self] folder in self?.trashFromSidebar(folder) }
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 420
        split.addSplitViewItem(sidebarItem)
        paneSplit.splitView.isVertical = true
        split.addSplitViewItem(NSSplitViewItem(viewController: paneSplit))
        addPreview()

        if let share = session.split, share > 0, share < 1 { paneShare = share }
        session.panes.prefix(2).forEach { addPane($0) }
        activePane = panes[min(max(session.activePane, 0), panes.count - 1)]
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1080, height: 680))
        window.center()
        window.setFrameAutosaveName("main")

        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.initialFirstResponder = activePane.list.table
        sizePreview()
        dividePanes()
        splitObserver = NotificationCenter.default.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification, object: paneSplit.splitView, queue: .main
        ) { [weak self] note in
            // Only a dragged divider carries its index; resizing the window does not change the user's choice.
            if note.userInfo?["NSSplitViewDividerIndex"] != nil { self?.dividerMoved() }
        }
        paneStateChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { splitObserver.map(NotificationCenter.default.removeObserver) }

    func windowWillClose(_ notification: Notification) {
        isClosing = true
        preview.close()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().orderOut(nil) }
        onClose(self)
    }

    func windowDidBecomeMain(_ notification: Notification) { saveSession() }

    // MARK: Panes

    private func addPane(_ session: Session.Pane) {
        let pane = PaneViewController(session: session)
        pane.showHidden = UserDefaults.standard.bool(forKey: "showHidden")
        pane.onActivate = { [weak self, weak pane] in pane.map { self?.activate($0) } }
        pane.onChange = { [weak self] in self?.paneStateChanged() }
        pane.onSwitchPane = { [weak self] in self?.focusOtherPane(nil) }
        pane.onQuickLook = { [weak self] in self?.quickLook(nil) }
        pane.onSelectionChange = { [weak self, weak pane] in
            guard let self, pane === self.activePane else { return }
            self.updatePreview()
            if self.isPreviewing { QLPreviewPanel.shared().reloadData() }
        }
        panes.append(pane)
        let item = NSSplitViewItem(viewController: pane)
        item.minimumThickness = 220
        paneSplit.addSplitViewItem(item)
    }

    private func activate(_ pane: PaneViewController) {
        guard pane !== activePane else { return }
        activePane = pane
        paneStateChanged()
        updatePreview()
    }

    private func paneStateChanged() {
        guard activePane != nil, let window else { return }
        for pane in panes { pane.pathBar.isMarkedActive = panes.count > 1 && pane === activePane }
        window.title = activePane.folder.displayName
        sidebar.highlight(activePane.folder)
        saveSession()
    }

    private func saveSession() {
        guard !isClosing, let active = panes.firstIndex(where: { $0 === activePane }) else { return }
        Session(panes: panes.map(\.session), activePane: active, split: panes.count > 1 ? Double(paneShare) : nil).save()
    }

    /// The width panes share, and how far the sidebar reaches over the left one.
    private var paneSpace: (inset: CGFloat, width: CGFloat) {
        let inset = paneSplit.view.safeAreaInsets.left
        return (inset, paneSplit.view.bounds.width - inset)
    }

    private func dividePanes() {
        guard panes.count > 1 else { return }
        // Laying out a new pane moves the divider too, which would replace the wanted share.
        let share = paneShare
        window?.layoutIfNeeded()
        let space = paneSpace
        paneSplit.splitView.setPosition(space.inset + space.width * share, ofDividerAt: 0)
    }

    private func dividerMoved() {
        let space = paneSpace
        guard panes.count > 1, space.width > 0 else { return }
        paneShare = min(max((panes[0].view.frame.maxX - space.inset) / space.width, 0.05), 0.95)
        saveSession()
    }

    private var otherPane: PaneViewController? { panes.first { $0 !== activePane } }

    private func closePane(_ pane: PaneViewController) {
        guard panes.count > 1, let item = paneSplit.splitViewItem(for: pane) else { return }
        panes.removeAll { $0 === pane }
        activePane = panes[0]
        paneSplit.removeSplitViewItem(item)
        paneStateChanged()
        updatePreview()
        focusList()
    }

    func focusList() { activePane.focusList() }

    /// Goes to a folder, or to a file's folder with the file selected.
    func reveal(_ url: URL) {
        if FileSystem.isDirectory(url) {
            activePane.navigate(to: url)
        } else {
            activePane.navigate(to: url.deletingLastPathComponent(), selecting: [url.lastPathComponent])
        }
        focusList()
    }

    private var selection: [FileItem] { activePane.selectedItems }
    private var isEditingText: Bool { (window as? BrowserWindow)?.isEditingText == true }

    // MARK: File actions

    @objc func newFile(_ sender: Any?) { create("未命名.txt", "新建文件") { operations, name, folder, _ in try operations.createFile(named: name, in: folder) } }
    @objc func newFolder(_ sender: Any?) { create("未命名文件夹", "新建文件夹") { operations, name, folder, _ in try operations.createFolder(named: name, in: folder) } }
    @objc func newFolderWithSelection(_ sender: Any?) {
        let items = selection.map(\.url)
        create("未命名文件夹", "新建文件夹") { try $0.createFolder(named: $1, containing: items, in: $2, cancellation: $3) }
    }

    private func create(_ name: String, _ title: String,
                        _ make: @escaping (FileOperations, String, URL, CancellationFlag) throws -> OperationResult) {
        let pane = activePane!, folder = pane.folder
        pane.focusList()
        OperationRunner.shared.perform(title, status: "正在\(title)…", in: window, work: { try make($0, name, folder, $1) }) { [weak self] result in
            self?.sidebar.refreshExpanded()
            guard !result.results.isEmpty, pane.folder.path == folder.path else { return }
            // A failure is about to be reported, which would interrupt the typing.
            pane.reload(selecting: result.results, then: result.failures.isEmpty ? { $0.renameSelected(isNew: true) } : nil)
        }
    }

    private func createFolderInSidebar(_ folder: URL) {
        let pane = activePane!
        if pane.folder.path != folder.path { pane.navigate(to: folder) }
        pane.focusList()
        OperationRunner.shared.perform("新建文件夹", status: "正在新建文件夹…", in: window, work: { operations, _ in
            try operations.createFolder(named: "未命名文件夹", in: folder)
        }) { [weak self] result in
            self?.sidebar.expand(folder)
            guard !result.results.isEmpty, pane.folder.path == folder.path else { return }
            pane.reload(selecting: result.results, then: result.failures.isEmpty ? { $0.renameSelected(isNew: true) } : nil)
        }
    }

    private func trashFromSidebar(_ folder: URL) {
        OperationRunner.shared.perform("删除“\(folder.displayName)”", status: "正在移到废纸篓…", in: window, work: { operations, _ in
            operations.moveToTrash([folder])
        }) { [weak self] _ in
            self?.panes.forEach { $0.reload() }
            self?.sidebar.refreshExpanded()
        }
    }

    @objc func openSelection(_ sender: Any?) { activePane.open(selection, inNewTab: false) }
    @objc func openInNewTab(_ sender: Any?) { activePane.open(selection, inNewTab: true) }
    @objc func renameSelection(_ sender: Any?) { activePane.list.renameSelected() }

    @objc func moveToTrash(_ sender: Any?) {
        let items = selection, pane = activePane!
        let title = items.count == 1 ? "删除“\(items[0].name)”" : "删除 \(items.count) 项"
        OperationRunner.shared.perform(title, status: "正在移到废纸篓…", in: window, work: { operations, _ in
            operations.moveToTrash(items.map(\.url))
        }, completion: { [weak self] _ in
            pane.reload()
            self?.sidebar.refreshExpanded()
        })
    }

    @objc func duplicateSelection(_ sender: Any?) { transfer(selection.map(\.url), to: activePane, .copy) }
    @objc func copyToOtherPane(_ sender: Any?) { otherPane.map { transfer(selection.map(\.url), to: $0, .copy) } }
    @objc func moveToOtherPane(_ sender: Any?) { otherPane.map { transfer(selection.map(\.url), to: $0, .move) } }

    @objc func copyToFolder(_ sender: NSMenuItem) { send(.copy, to: sender.representedObject as? URL) }
    @objc func moveToFolder(_ sender: NSMenuItem) { send(.move, to: sender.representedObject as? URL) }

    /// Sends the selection to a folder without going there. Without a folder, asks for one.
    private func send(_ kind: TransferKind, to folder: URL?) {
        let sources = selection.map(\.url), pane = activePane!
        let transfer = { [weak self] (target: URL) in
            OperationRunner.shared.transfer(sources, into: target, kind: kind, in: self?.window) { [weak self] result in
                pane.reload(selecting: result.results)
                self?.sidebar.refreshExpanded()
            }
        }
        if let folder { return transfer(folder) }
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = pane.folder
        panel.prompt = kind == .copy ? "拷贝到这里" : "移动到这里"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let target = panel.url else { return }
            // Let the sheet go away first, so a question about conflicts can open.
            DispatchQueue.main.async { transfer(target) }
        }
    }

    private func transfer(_ sources: [URL], to pane: PaneViewController, _ kind: TransferKind,
                          completion: @escaping (OperationResult) -> Void = { _ in }) {
        OperationRunner.shared.transfer(sources, into: pane.folder, kind: kind, in: window) { [weak self] result in
            pane.reload(selecting: result.results)
            self?.sidebar.refreshExpanded()
            completion(result)
        }
    }

    @objc func revealInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting(selection.isEmpty ? [activePane.folder] : selection.map(\.url))
    }

    // MARK: Clipboard and undo

    @objc func copy(_ sender: Any?) { FileClipboard.write(selection.map(\.url), cut: false) }
    @objc func cut(_ sender: Any?) { FileClipboard.write(selection.map(\.url), cut: true) }
    @objc func paste(_ sender: Any?) { paste(moving: FileClipboard.isCut) }
    @objc func pasteMoving(_ sender: Any?) { paste(moving: true) }

    private func paste(moving: Bool) {
        let sources = FileClipboard.urls, isCut = FileClipboard.isCut, changeCount = FileClipboard.changeCount
        transfer(sources, to: activePane, moving ? .move : .copy) { result in
            let moved = result.changes.compactMap { change -> URL? in
                if case .moved(let from, _) = change { return from } else { return nil }
            }
            guard !moved.isEmpty, FileClipboard.changeCount == changeCount else { return }
            // Moved files are gone from where the clipboard points; skipped ones can still be pasted elsewhere.
            // Paths in `results` now hold what was just moved there, even if a clipboard file used to be there.
            let handled = Set((moved + result.results).map(\.path))
            let remaining = sources.filter { !handled.contains($0.path) }
            remaining.isEmpty ? FileClipboard.clear() : FileClipboard.write(remaining, cut: isCut)
        }
    }

    @objc func copyPath(_ sender: Any?) {
        let paths = selection.isEmpty ? [activePane.folder.path] : selection.map(\.url.path)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        NotificationCenter.default.post(name: FileClipboard.didChange, object: nil)
    }

    func undoFileOperation() { OperationRunner.shared.undo(in: window, completion: showResult) }
    func redoFileOperation() { OperationRunner.shared.redo(in: window, completion: showResult) }

    @objc func cancelFileOperation(_ sender: Any?) { OperationRunner.shared.cancel() }

    private func showResult(_ result: OperationResult) {
        panes.forEach { $0.reload(selecting: result.results) }
        sidebar.refreshExpanded()
    }

    // MARK: Going places

    @objc func goUp(_ sender: Any?) { activePane.goUp() }
    @objc func goBack(_ sender: Any?) { activePane.goBack() }
    @objc func goForward(_ sender: Any?) { activePane.goForward() }
    @objc func editPath(_ sender: Any?) { activePane.pathBar.edit() }
    @objc func goHome(_ sender: Any?) { reveal(FileManager.default.homeDirectoryForCurrentUser) }
    @objc func goDesktop(_ sender: Any?) { goStandard(.desktopDirectory) }
    @objc func goDownloads(_ sender: Any?) { goStandard(.downloadsDirectory) }
    @objc func toggleFavorite(_ sender: Any?) { activePane.toggleFavorite() }

    @objc func goToRepresentedFolder(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { reveal(url) }
    }

    @objc func goToFavorite(_ sender: NSMenuItem) {
        let favorites = AppDelegate.folders.favorites
        guard favorites.indices.contains(sender.tag) else { return }
        activePane.navigate(to: favorites[sender.tag])
        focusList()
    }

    private func goStandard(_ directory: FileManager.SearchPathDirectory) {
        if let url = FileManager.default.urls(for: directory, in: .userDomainMask).first { reveal(url) }
    }

    // MARK: Tabs and view

    @objc func newTab(_ sender: Any?) { activePane.openTab(activePane.folder) }
    @objc func nextTab(_ sender: Any?) { activePane.cycleTab(by: 1) }
    @objc func previousTab(_ sender: Any?) { activePane.cycleTab(by: -1) }
    @objc func selectTab(_ sender: NSMenuItem) { activePane.selectTab(sender.tag) }

    @objc func closeTab(_ sender: Any?) {
        if isPreviewing {
            QLPreviewPanel.shared().orderOut(nil)
        } else if activePane.tabCount > 1 {
            activePane.closeActiveTab()
        } else if panes.count > 1 {
            closePane(activePane)
        } else {
            window?.performClose(sender)
        }
    }

    @objc func toggleDualPane(_ sender: Any?) {
        if let otherPane { return closePane(otherPane) }
        addPane(Session.Pane(tabs: [activePane.folder.path], activeTab: 0))
        paneShare = 0.5
        dividePanes()
        activate(panes[1])
        focusList()
    }

    @objc func focusOtherPane(_ sender: Any?) { otherPane?.focusList() }
    @objc func refresh(_ sender: Any?) {
        activePane.reload()
        sidebar.refreshExpanded()
    }

    @objc func toggleHiddenFiles(_ sender: Any?) {
        let show = !activePane.showHidden
        UserDefaults.standard.set(show, forKey: "showHidden")
        panes.forEach { $0.showHidden = show }
        sidebar.showHidden = show
    }

    // MARK: Preview pane

    private func addPreview() {
        previewItem.canCollapse = true
        previewItem.minimumThickness = 240
        // Resizing the window changes the file list, not the preview.
        previewItem.holdingPriority = .defaultLow + 1
        previewItem.isCollapsed = !UserDefaults.standard.bool(forKey: "showPreview")
        split.addSplitViewItem(previewItem)
        preview.onLeave = { [weak self] in self?.focusList() }
        preview.onReveal = { [weak self] in self?.reveal($0) }
        NotificationCenter.default.addObserver(self, selector: #selector(splitResized), name: NSSplitView.didResizeSubviewsNotification,
                                               object: split.splitView)
        // Dragging the divider can collapse the pane too.
        previewObservation = previewItem.observe(\.isCollapsed, options: .initial) { [weak self] item, _ in
            guard let self, !self.isClosing else { return }
            self.preview.isActive = !item.isCollapsed
            UserDefaults.standard.set(!item.isCollapsed, forKey: "showPreview")
        }
    }

    @objc private func splitResized(_ notification: Notification) {
        guard notification.userInfo?["NSSplitViewDividerIndex"] as? Int == 1, NSApp.currentEvent?.type == .leftMouseDragged,
              !previewItem.isCollapsed else { return }
        UserDefaults.standard.set(preview.view.frame.width, forKey: "previewWidth")
    }

    /// Restores the width the divider was last dragged to.
    private func sizePreview() {
        guard !previewItem.isCollapsed else { return }
        split.view.layoutSubtreeIfNeeded()
        let saved = UserDefaults.standard.double(forKey: "previewWidth")
        let width = saved > 0 ? saved : min(max(split.view.bounds.width * 0.36, 320), 560)
        split.splitView.setPosition(split.view.bounds.width - width, ofDividerAt: 1)
    }

    private func updatePreview() { preview.show(selection) }

    @objc func togglePreview(_ sender: Any?) {
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: preview.view) == true
        previewItem.isCollapsed.toggle()
        sizePreview()
        if hadFocus { focusList() }
    }

    @objc func togglePreviewSource(_ sender: Any?) {
        if previewItem.isCollapsed {
            previewItem.isCollapsed = false
            sizePreview()
        } else {
            preview.setShowsSource(!preview.isShowingSource)
        }
    }

    // MARK: Validation

    private func isAvailable(_ action: Selector?) -> Bool {
        let hasSelection = !selection.isEmpty
        switch action {
        // These share shortcuts with text editing, or would act on files behind an open text field.
        case #selector(moveToTrash(_:)), #selector(duplicateSelection(_:)), #selector(openSelection(_:)),
             #selector(openInNewTab(_:)), #selector(copy(_:)), #selector(cut(_:)), #selector(newFolderWithSelection(_:)),
             #selector(copyToFolder(_:)), #selector(moveToFolder(_:)):
            return hasSelection && !isEditingText
        case #selector(quickLook(_:)):
            return (hasSelection || isPreviewing) && !isEditingText
        case #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)):
            return hasSelection && !isEditingText && otherPane != nil
        case #selector(renameSelection(_:)):
            return selection.count == 1 && !isEditingText
        case #selector(paste(_:)), #selector(pasteMoving(_:)):
            return FileClipboard.hasFiles && !isEditingText
        case #selector(cancelFileOperation(_:)):
            return OperationRunner.shared.isBusy
        case #selector(goUp(_:)):
            return activePane.folder.path != "/" && !isEditingText
        case #selector(goBack(_:)):
            return activePane.canGoBack
        case #selector(goForward(_:)):
            return activePane.canGoForward
        case #selector(togglePreviewSource(_:)):
            return PreviewViewController.canSwitchMode(selection)
        case #selector(focusOtherPane(_:)):
            return otherPane != nil
        case #selector(nextTab(_:)), #selector(previousTab(_:)):
            return activePane.tabCount > 1
        default:
            return true
        }
    }
}

extension MainWindowController: NSMenuItemValidation, NSToolbarItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleDualPane(_:)): item.state = panes.count > 1 ? .on : .off
        case #selector(toggleHiddenFiles(_:)): item.state = activePane.showHidden ? .on : .off
        case #selector(togglePreview(_:)): item.state = previewItem.isCollapsed ? .off : .on
        case #selector(togglePreviewSource(_:)):
            // A hidden pane opens in the view used last.
            item.title = preview.isShowingSource == previewItem.isCollapsed ? "预览源码" : "预览渲染效果"
        case #selector(toggleFavorite(_:)):
            item.title = AppDelegate.folders.isFavorite(activePane.folder) ? "取消收藏当前文件夹" : "收藏当前文件夹"
        case #selector(goToFavorite(_:)): return AppDelegate.folders.favorites.indices.contains(item.tag)
        default: break
        }
        return isAvailable(item.action)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isAvailable(item.action) }
}

extension MainWindowController: NSToolbarDelegate {
    private static let buttons: [(id: String, symbol: String, label: String, action: Selector)] = [
        ("back", "chevron.left", "后退（⌘[）", #selector(goBack(_:))),
        ("forward", "chevron.right", "前进（⌘]）", #selector(goForward(_:))),
        ("newFile", "doc.badge.plus", "新建文件（⌥⌘N）", #selector(newFile(_:))),
        ("newFolder", "folder.badge.plus", "新建文件夹（⇧⌘N）", #selector(newFolder(_:))),
        ("newTab", "plus.square.on.square", "新建标签页（⌘T）", #selector(newTab(_:))),
        ("dual", "rectangle.split.2x1", "双栏（⌘\\）", #selector(toggleDualPane(_:))),
        ("preview", "sidebar.right", "预览（⇧⌘P）", #selector(togglePreview(_:))),
    ]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let ids = Self.buttons.map { NSToolbarItem.Identifier($0.id) }
        return [.toggleSidebar, .sidebarTrackingSeparator] + ids.prefix(2) + [.flexibleSpace] + ids.dropFirst(2)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let button = Self.buttons.first(where: { $0.id == identifier.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.image = NSImage(systemSymbolName: button.symbol, accessibilityDescription: button.label)
        item.label = button.label
        item.toolTip = button.label
        item.isBordered = true
        item.isNavigational = ["back", "forward"].contains(button.id)
        item.target = self
        item.action = button.action
        return item
    }
}

// MARK: - Quick Look

extension MainWindowController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var isPreviewing: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    @objc func quickLook(_ sender: Any?) {
        if isPreviewing {
            QLPreviewPanel.shared().orderOut(nil)
        } else if !selection.isEmpty {
            QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selection.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        selection.indices.contains(index) ? selection[index].url as NSURL : nil
    }

    /// Arrow keys keep moving through the file list while the preview is open.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, [125, 126].contains(event.keyCode) else { return false }
        activePane.list.table.keyDown(with: event)
        return true
    }
}
