import Foundation
import Testing
@testable import URMix

@Suite struct ChangeHistoryTests {
    let fader = Param(id: 90), other = Param(id: 91)
    let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func oneDragIsOneStep() {
        var history = ChangeHistory()
        for step in 0..<20 { history.record(fader, from: step, to: step + 1, at: start + Double(step) * 0.5) }
        #expect(history.undos == [.init(before: [fader: 0], after: [fader: 20])])
    }

    @Test func pauseOrAnotherControlStartsAStep() {
        var history = ChangeHistory()
        history.record(fader, from: 0, to: 1, at: start)
        history.record(fader, from: 1, to: 2, at: start + 0.8)
        history.record(other, from: 5, to: 6, at: start + 1)
        history.record(fader, from: 2, to: 3, at: start + 1.01)
        #expect(history.undos.count == 3)
        #expect(history.undos.last == .init(before: [other: 5, fader: 2], after: [other: 6, fader: 3]))
    }

    @Test func undoAndRedoWalkTheSameSteps() {
        var history = ChangeHistory()
        #expect(history.undo() == nil && history.redo() == nil)
        history.record(fader, from: 0, to: 1, at: start)
        history.record(other, from: 5, to: 6, at: start + 1)
        #expect(history.undo() == [other: 5] && history.undo() == [fader: 0] && history.undo() == nil)
        #expect(history.redo() == [fader: 1] && history.redo() == [other: 6] && history.redo() == nil)
    }

    /// A move straight after an undo is a step of its own, and ends the chance to redo.
    @Test func newMoveDropsRedo() {
        var history = ChangeHistory()
        history.record(fader, from: 0, to: 1, at: start)
        history.record(fader, from: 1, to: 2, at: start + 1)
        _ = history.undo()
        history.record(fader, from: 1, to: 9, at: start + 1.01)
        #expect(history.redos.isEmpty && history.undos.count == 2 && history.undo() == [fader: 1])
    }

    @Test func oldestStepsFallOff() {
        var history = ChangeHistory()
        for step in 0..<150 { history.record(fader, from: step, to: step + 1, at: start + Double(step)) }
        #expect(history.undos.count == 100 && history.undos.first?.before == [fader: 50])
    }
}
