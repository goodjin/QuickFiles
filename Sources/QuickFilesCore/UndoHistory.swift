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

    /// Call with the result of reverting an undone entry. What could not be reverted stays undoable.
    public mutating func finishedUndo(_ title: String, _ result: OperationResult) {
        let inverse = result.changes, remaining = result.retryable
        if !remaining.isEmpty { undoStack.append(Entry(title: title, changes: remaining)) }
        if !inverse.isEmpty { redoStack.append(Entry(title: title, changes: inverse)) }
    }

    public mutating func finishedRedo(_ title: String, _ result: OperationResult) {
        let inverse = result.changes, remaining = result.retryable
        if !remaining.isEmpty { redoStack.append(Entry(title: title, changes: remaining)) }
        if !inverse.isEmpty { undoStack.append(Entry(title: title, changes: inverse)) }
    }
}
