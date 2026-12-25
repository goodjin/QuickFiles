import AppKit
import QuickFilesCore

/// Shows the current folder as clickable segments, and turns into a text field for typing.
final class PathBarView: NSView, NSTextFieldDelegate {
    var onGo: (PathJump.Destination) -> Void = { _ in }
    var onUp: () -> Void = {}
    var onToggleFavorite: () -> Void = {}
    var onFocus: () -> Void = {}
    var onFinish: () -> Void = {}
    var showHidden: () -> Bool = { false }

    private let segments = NSPathControl()
    private let field = NSTextField()
    private let star: NSButton
    private let upButton: NSButton
    private let well = FillView()
    private lazy var panel = SuggestionPanel { [weak self] in self?.go(.folder($0)) }

    private var folder = FileManager.default.homeDirectoryForCurrentUser
    private var generation = 0
    private var hasFreshSuggestions = true
    private let queue = DispatchQueue(label: "QuickFiles.suggestions", qos: .userInteractive)

    override init(frame: NSRect) {
        star = .symbol("star", "收藏当前文件夹", target: NSNull(), action: #selector(toggleFavorite))
        upButton = .symbol("arrow.up", "上级文件夹（⌘↑）", target: NSNull(), action: #selector(goUp))
        super.init(frame: frame)
        for button in [star, upButton] { button.target = self }

        segments.pathStyle = .standard
        segments.isEditable = false
        segments.focusRingType = .none
        segments.refusesFirstResponder = true
        segments.target = self
        segments.action = #selector(clickedSegment)
        segments.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        segments.font = .systemFont(ofSize: 12)
        segments.toolTip = "点按空白处或按 ⌘L 输入路径"

        field.delegate = self
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.isHidden = true
        field.placeholderString = "输入路径，或文件夹名称中的几个字"
        field.setAccessibilityLabel("路径")
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true

        for view in [upButton, well, segments, field, star] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),
            upButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Look.margin),
            well.leadingAnchor.constraint(equalTo: upButton.trailingAnchor, constant: 6),
            well.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Look.margin),
            well.heightAnchor.constraint(equalToConstant: Look.controlHeight),
            segments.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 6),
            segments.trailingAnchor.constraint(equalTo: star.leadingAnchor, constant: -4),
            field.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: segments.trailingAnchor),
            star.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -4),
        ])
        for button in [upButton, star] {
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        }
        for view in [upButton, well, segments, field, star] {
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(folder: URL, isFavorite: Bool) {
        let moved = folder.path != self.folder.path
        self.folder = folder
        segments.url = folder
        styleSegments()
        upButton.isEnabled = folder.path != "/"
        star.image = NSImage(systemSymbolName: isFavorite ? "star.fill" : "star",
                             accessibilityDescription: isFavorite ? "取消收藏" : "收藏当前文件夹")
        star.contentTintColor = isFavorite ? .systemYellow : nil
        star.toolTip = isFavorite ? "取消收藏" : "收藏当前文件夹"
        if moved { finish() }
    }

    /// Set for the pane that takes keyboard commands while two are open.
    var isMarkedActive = false {
        didSet { if isMarkedActive != oldValue { styleSegments() } }
    }

    private func styleSegments() {
        let isEditing = !field.isHidden
        well.fill = isMarkedActive && !isEditing ? .controlAccentColor.withAlphaComponent(0.12) : Look.well
        well.stroke = isEditing ? .controlAccentColor : nil
        let items = segments.pathItems
        for (index, item) in items.enumerated() {
            let isLast = index == items.count - 1
            item.image = nil
            item.attributedTitle = NSAttributedString(string: item.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: isLast ? .medium : .regular),
                .foregroundColor: !isLast ? .secondaryLabelColor : isMarkedActive ? .controlAccentColor : NSColor.labelColor,
            ])
        }
        segments.pathItems = items
    }

    @objc func edit() {
        onFocus()
        // An open preview would keep the keyboard.
        window?.makeKey()
        // Focusing the field again would end editing, which closes it.
        if let editor = field.currentEditor() { return editor.selectAll(nil) }
        field.stringValue = folder.path
        field.isHidden = false
        segments.isHidden = true
        styleSegments()
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        // Before anything is typed, ↓ and ↩ go back to a recent folder.
        show(recentFolders)
    }

    @objc private func clickedSegment() {
        if let url = segments.clickedPathItem?.url {
            onFocus()
            onGo(.folder(url))
        } else {
            edit()
        }
    }

    /// The rounded background reaches past the segments, and all of it opens the field.
    override func mouseDown(with event: NSEvent) {
        guard field.isHidden, well.frame.contains(convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
        edit()
    }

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

    private var recentFolders: [URL] {
        Array(AppDelegate.folders.recents.filter { $0.path != folder.path }.prefix(8))
    }

    private func suggestionSearch() -> () -> [URL] {
        if PathJump.clean(field.stringValue).isEmpty {
            let recents = recentFolders
            return { recents }
        }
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
        let isUntouched = field.stringValue.isEmpty || field.stringValue == folder.path
        urls.isEmpty && !isSearching ? panel.hide() : panel.show(urls, below: well, selectsFirst: !isUntouched)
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
        styleSegments()
    }
}
