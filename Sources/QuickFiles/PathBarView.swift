import AppKit
import QuickFilesCore

/// Shows the current folder as clickable segments, and turns into a text field for typing.
final class PathBarView: FillView, NSTextFieldDelegate {
    var onGo: (PathJump.Destination) -> Void = { _ in }
    var onUp: () -> Void = {}
    var onBack: () -> Void = {}
    var onForward: () -> Void = {}
    var onToggleFavorite: () -> Void = {}
    var onFocus: () -> Void = {}
    var onFinish: () -> Void = {}
    var showHidden: () -> Bool = { false }

    private let segments = NSPathControl()
    private let field = NSTextField()
    private let star: NSButton
    private let backButton: NSButton
    private let forwardButton: NSButton
    private let upButton: NSButton
    private let editButton: NSButton
    private let marker = FillView(Theme.accent)
    private lazy var buttonsLeading = backButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)

    /// Keeps clear of the window buttons.
    var leadingInset: CGFloat = 0 {
        didSet { buttonsLeading.constant = leadingInset + 4 }
    }
    private lazy var panel = SuggestionPanel { [weak self] in self?.go(.folder($0)) }

    private var folder = FileManager.default.homeDirectoryForCurrentUser
    private var generation = 0
    private var hasFreshSuggestions = true
    private let queue = DispatchQueue(label: "QuickFiles.suggestions", qos: .userInteractive)

    init() {
        backButton = .symbol("chevron.left", "后退（⌘[）", target: NSNull(), action: #selector(goBack))
        forwardButton = .symbol("chevron.right", "前进（⌘]）", target: NSNull(), action: #selector(goForward))
        star = .symbol("star", "收藏当前文件夹", target: NSNull(), action: #selector(toggleFavorite))
        upButton = .symbol("arrow.up", "上级文件夹（⌘↑）", target: NSNull(), action: #selector(goUp))
        editButton = .symbol("character.cursor.ibeam", "输入路径或名称（⌘L）", target: NSNull(), action: #selector(edit))
        super.init(Theme.chrome)
        for button in [star, backButton, forwardButton, upButton, editButton] { button.target = self }

        segments.pathStyle = .standard
        segments.isEditable = false
        segments.focusRingType = .none
        segments.refusesFirstResponder = true
        segments.target = self
        segments.action = #selector(clickedSegment)
        segments.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        field.delegate = self
        field.isBordered = false
        field.focusRingType = .none
        field.backgroundColor = Theme.background
        field.textColor = Theme.text
        field.font = Theme.name
        field.isHidden = true
        field.placeholderString = "输入路径，或文件夹名称中的几个字"
        field.setAccessibilityLabel("路径")
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true

        for view in [backButton, forwardButton, upButton, segments, field, editButton, star, marker] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Theme.barHeight),
            buttonsLeading,
            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor),
            upButton.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor),
            segments.leadingAnchor.constraint(equalTo: upButton.trailingAnchor, constant: 6),
            segments.trailingAnchor.constraint(equalTo: editButton.leadingAnchor, constant: -6),
            field.leadingAnchor.constraint(equalTo: segments.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: segments.trailingAnchor),
            star.leadingAnchor.constraint(equalTo: editButton.trailingAnchor),
            star.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            marker.leadingAnchor.constraint(equalTo: leadingAnchor),
            marker.trailingAnchor.constraint(equalTo: trailingAnchor),
            marker.bottomAnchor.constraint(equalTo: bottomAnchor),
            marker.heightAnchor.constraint(equalToConstant: 2),
        ])
        for button in [backButton, forwardButton, upButton, editButton, star] {
            button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        }
        for view in [backButton, forwardButton, upButton, segments, field, editButton, star] {
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(folder: URL, isFavorite: Bool, canGoBack: Bool, canGoForward: Bool) {
        self.folder = folder
        showSegments()
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
        upButton.isEnabled = folder.path != "/"
        star.image = NSImage(systemSymbolName: isFavorite ? "star.fill" : "star",
                             accessibilityDescription: isFavorite ? "取消收藏" : "收藏当前文件夹")
        star.contentTintColor = isFavorite ? Theme.accent : Theme.dim
        star.toolTip = isFavorite ? "取消收藏" : "收藏当前文件夹"
    }

    var isMarkedActive = true {
        didSet {
            guard isMarkedActive != oldValue else { return }
            color = isMarkedActive ? Theme.chrome : Theme.chromeInactive
            marker.color = isMarkedActive ? Theme.accent : Theme.line
            showSegments()
        }
    }

    /// Text only, with the current folder standing out.
    private func showSegments() {
        segments.url = folder
        let items = segments.pathItems
        for (index, item) in items.enumerated() {
            let isLast = index == items.count - 1
            item.image = nil
            item.attributedTitle = NSAttributedString(string: item.title, attributes: [
                .font: isLast ? Theme.folderName : Theme.name,
                .foregroundColor: isLast ? (isMarkedActive ? Theme.accent : Theme.text) : Theme.dim,
            ])
        }
        segments.pathItems = items
    }

    @objc func edit() {
        onFocus()
        field.stringValue = folder.path
        field.isHidden = false
        segments.isHidden = true
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    @objc private func clickedSegment() {
        if let url = segments.clickedPathItem?.url {
            onFocus()
            onGo(.folder(url))
        } else {
            edit()
        }
    }

    @objc private func goBack() { onFocus(); onBack() }
    @objc private func goForward() { onFocus(); onForward() }
    @objc private func goUp() { onFocus(); onUp() }
    @objc private func toggleFavorite() { onToggleFavorite() }

    // MARK: Typing

    func controlTextDidChange(_ notification: Notification) {
        generation += 1
        let current = generation
        hasFreshSuggestions = false
        let find = suggestionSearch()
        queue.async { [weak self] in
            let urls = find()
            DispatchQueue.main.async {
                guard let self, self.generation == current, !self.field.isHidden else { return }
                self.hasFreshSuggestions = true
                self.show(urls)
            }
        }
    }

    private func suggestionSearch() -> () -> [URL] {
        let text = field.stringValue, folder = folder, hidden = showHidden()
        let known = AppDelegate.folders.favorites + AppDelegate.folders.recents
        let home = FileManager.default.homeDirectoryForCurrentUser
        return { PathJump.suggestions(for: text, relativeTo: folder, home: home, known: known, showHidden: hidden) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            panel.moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)):
            panel.moveSelection(by: -1)
        case #selector(NSResponder.insertTab(_:)):
            complete()
        case #selector(NSResponder.insertNewline(_:)):
            confirm()
        case #selector(NSResponder.cancelOperation(_:)):
            finish()
        default:
            return false
        }
        return true
    }

    private func refreshSuggestionsIfNeeded() {
        guard !hasFreshSuggestions else { return }
        generation += 1
        hasFreshSuggestions = true
        show(suggestionSearch()())
    }

    private func show(_ urls: [URL]) {
        // Emptying the field, or typing the full path of a file or an empty folder, is not a failed search.
        let isSearching = !PathJump.clean(field.stringValue).isEmpty && typedDestination == nil
        urls.isEmpty && !isSearching ? panel.hide() : panel.show(urls, below: field)
    }

    private var typedDestination: PathJump.Destination? {
        PathJump.destination(for: field.stringValue, relativeTo: folder,
                             home: FileManager.default.homeDirectoryForCurrentUser)
    }

    private func complete() {
        refreshSuggestionsIfNeeded()
        guard let url = panel.selected else { return }
        field.stringValue = url.path == "/" ? "/" : url.abbreviatedPath + "/"
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    private func confirm() {
        refreshSuggestionsIfNeeded()
        let typed = typedDestination
        let suggestion = panel.selected.map(PathJump.Destination.folder)
        // What was typed in full wins, unless the user picked a suggestion with the arrow keys.
        guard let destination = panel.wasNavigated ? suggestion ?? typed : typed ?? suggestion else {
            return NSSound.beep()
        }
        go(destination)
    }

    private func go(_ destination: PathJump.Destination) {
        finish()
        onGo(destination)
    }

    private func finish() {
        guard !field.isHidden else { return }
        close()
        onFinish()
    }

    func controlTextDidEndEditing(_ notification: Notification) { close() }

    private func close() {
        generation += 1
        hasFreshSuggestions = true
        panel.hide()
        field.isHidden = true
        segments.isHidden = false
    }
}
