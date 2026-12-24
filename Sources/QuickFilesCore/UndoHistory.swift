/// Undo and redo stacks of whole user actions ("移动 3 项"), each made of one or more file changes.
public struct UndoHistory {
    public struct Entry {
        public let title: String
        public let changes: [FileChange]
        /// Identifiers of the external disks involved, by name.
        public let disks: [String: String]
    }

    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []

    public init() {}

    public var undoTitle: String? { undoStack.last?.title }
    public var redoTitle: String? { redoStack.last?.title }

    public mutating func record(_ title: String, _ changes: [FileChange]) {
        guard !changes.isEmpty else { return }
        let names = Set(changes.flatMap(\.urls).compactMap(FileSystem.diskName))
        let disks = Dictionary(uniqueKeysWithValues: names.compactMap { name in
            FileSystem.diskIdentifier(name).map { (name, $0) }
        })
        undoStack.append(Entry(title: title, changes: changes, disks: disks))
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    public mutating func takeUndo() -> Entry? { undoStack.popLast() }
    public mutating func takeRedo() -> Entry? { redoStack.popLast() }

    /// Call with the outcome of reverting an entry. What was blocked stays available for another try.
    public mutating func finishedUndo(_ entry: Entry, _ result: OperationResult) {
        if !result.blocked.isEmpty { undoStack.append(Entry(title: entry.title, changes: result.blocked, disks: entry.disks)) }
        if !result.changes.isEmpty { redoStack.append(Entry(title: entry.title, changes: result.changes, disks: entry.disks)) }
    }

    public mutating func finishedRedo(_ entry: Entry, _ result: OperationResult) {
        if !result.blocked.isEmpty { redoStack.append(Entry(title: entry.title, changes: result.blocked, disks: entry.disks)) }
        if !result.changes.isEmpty { undoStack.append(Entry(title: entry.title, changes: result.changes, disks: entry.disks)) }
    }
}
