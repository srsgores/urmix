import Foundation

/// Undo and redo for mixer moves. One drag, one switch or one recalled snapshot is one step.
struct ChangeHistory {
    struct Step: Equatable {
        var before: [Param: Int] = [:]
        var after: [Param: Int] = [:]
    }

    private(set) var undos: [Step] = []
    private(set) var redos: [Step] = []
    private var lastChange = Date.distantPast
    private static let limit = 100

    /// Joins the running step while the same control keeps moving, or when several change at once.
    mutating func record(_ param: Param, from old: Int, to new: Int, at now: Date = Date()) {
        let gap = now.timeIntervalSince(lastChange)
        let joins = gap < 0.05 || (gap < 0.7 && undos.last?.before[param] != nil)
        if !joins || undos.isEmpty { undos.append(Step()) }
        if undos.count > Self.limit { undos.removeFirst() }
        if undos[undos.count - 1].before[param] == nil { undos[undos.count - 1].before[param] = old }
        undos[undos.count - 1].after[param] = new
        redos = []
        lastChange = now
    }

    /// Whatever comes next starts a new step.
    mutating func endStep() {
        lastChange = .distantPast
    }

    mutating func undo() -> [Param: Int]? {
        // A switch flicked there and back is no step at all.
        while let step = undos.last, step.before == step.after { undos.removeLast() }
        guard let step = undos.popLast() else { return nil }
        redos.append(step)
        lastChange = .distantPast
        return step.before
    }

    mutating func redo() -> [Param: Int]? {
        guard let step = redos.popLast() else { return nil }
        undos.append(step)
        lastChange = .distantPast
        return step.after
    }
}
