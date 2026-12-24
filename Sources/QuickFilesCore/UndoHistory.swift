/// Undo and redo stacks of whole user actions ("移动 3 项"), each made of one or more file changes.
public struct UndoHistory {
    public struct Entry {
        public let title: String
        public let changes: [FileChange]
    }

    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []

    public init() {}

    public var undoTitle: String? { undoStack.last?.title }
    public var redoTitle: String? { redoStack.last?.title }

    public mutating func record(_ title: String, _ changes: [FileChange]) {
        guard !changes.isEmpty else { return }
        undoStack.append(Entry(title: title, changes: changes))
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    public mutating func takeUndo() -> Entry? { undoStack.popLast() }
    public mutating func takeRedo() -> Entry? { redoStack.popLast() }

    /// Call with the outcome of reverting an entry. What was blocked stays available for another try.
    public mutating func finishedUndo(_ title: String, _ result: OperationResult) {
        if !result.blocked.isEmpty { undoStack.append(Entry(title: title, changes: result.blocked)) }
        if !result.changes.isEmpty { redoStack.append(Entry(title: title, changes: result.changes)) }
    }

    public mutating func finishedRedo(_ title: String, _ result: OperationResult) {
        if !result.blocked.isEmpty { redoStack.append(Entry(title: title, changes: result.blocked)) }
        if !result.changes.isEmpty { undoStack.append(Entry(title: title, changes: result.changes)) }
    }
}
