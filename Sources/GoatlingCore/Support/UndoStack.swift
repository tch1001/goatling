import Foundation
public struct EditSnapshot: Sendable, Equatable {
    public var clips: [Clip]
    public var edit: EditState
    public init(clips: [Clip], edit: EditState) { self.clips = clips; self.edit = edit }
}
public struct UndoStack<Value: Sendable>: Sendable {
    private var past: [(String, Value)] = []
    private var future: [(String, Value)] = []
    public let limit: Int
    public init(limit: Int = 200) { self.limit = max(1, limit) }
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    public var undoLabel: String? { past.last?.0 }
    public mutating func push(_ value: Value, label: String) {
        past.append((label, value)); if past.count > limit { past.removeFirst(past.count - limit) }; future.removeAll()
    }
    public mutating func undo(current: Value) -> Value? {
        guard let (label, value) = past.popLast() else { return nil }
        future.append((label, current)); return value
    }
    public mutating func redo(current: Value) -> Value? {
        guard let (label, value) = future.popLast() else { return nil }
        past.append((label, current)); return value
    }
    public mutating func clear() { past.removeAll(); future.removeAll() }
}
