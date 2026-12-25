import Foundation
import Testing
@testable import URMix

@MainActor @Suite struct MixerTests {
    let main = Param(id: ID.mainLevel)
    let mic = Param(id: ID.channelOn, index: 0), guitar = Param(id: ID.channelOn, index: 1), daw = Param(id: ID.dawOn)
    let micLevel = Param(id: ID.channelLevel, index: 0)

    func line(_ index: Int) -> Param { Param(id: ID.lineLevel + index) }

    // MARK: Solo

    @Test func soloGivesSwitchesBack() async {
        await withRig { rig in
            rig.link.report([guitar: 0])
            let before = rig.mixer.values
            rig.mixer.toggleSolo(mic, bus: 0)
            #expect(Mixer.sources(bus: 0).filter { rig.mixer.value($0) == 1 } == [mic])
            #expect(rig.link.last(daw) == 0)
            #expect(rig.mixer.levels()[daw] == 1 && rig.mixer.levels()[guitar] == 0)
            rig.mixer.toggleSolo(daw, bus: 0)
            #expect(rig.mixer.value(mic) == 1 && rig.mixer.value(daw) == 1)
            rig.mixer.toggleSolo(mic, bus: 0)
            rig.mixer.toggleSolo(daw, bus: 0)
            #expect(rig.mixer.values == before)
            #expect(rig.mixer.soloed.isEmpty && !rig.mixer.canUndo)
        }
    }

    @Test func releaseSoloCoversEveryMix() async {
        await withRig { rig in
            let before = rig.mixer.values
            rig.mixer.toggleSolo(mic, bus: 0)
            rig.mixer.toggleSolo(Param(id: ID.dawOn + 1), bus: 1)
            rig.mixer.releaseSolo()
            #expect(rig.mixer.values == before && rig.mixer.soloed.isEmpty)
        }
    }

    @Test func mutingByHandSurvivesSolo() async {
        await withRig { rig in
            rig.mixer.toggleSolo(mic, bus: 0)
            rig.mixer.toggle(mic)
            #expect(rig.mixer.levels()[mic] == 0)
            rig.mixer.releaseSolo()
            #expect(rig.mixer.value(mic) == 0 && rig.mixer.value(guitar) == 1)
        }
    }

    @Test func copyingASoloedMixTakesLastingSwitches() async {
        await withRig { rig in
            rig.link.report([guitar: 0, micLevel: 64])
            rig.mixer.toggleSolo(mic, bus: 0)
            rig.mixer.copyMix(from: 0, to: 2)
            #expect(rig.mixer.value(Param(id: ID.dawOn + 2)) == 1)
            #expect(rig.mixer.value(Param(id: ID.channelOn + 2, index: 1)) == 0)
            #expect(rig.mixer.value(Param(id: ID.channelLevel + 2, index: 0)) == 64)
        }
    }

    /// The solo already holds the target's switch off, so the copied mute is not a visible change, but it must still land.
    @Test func copyingOntoASoloedMixKeepsMutes() async {
        await withRig { rig in
            rig.link.report([guitar: 0])
            rig.mixer.toggleSolo(Param(id: ID.channelOn + 1, index: 0), bus: 1)
            rig.mixer.copyMix(from: 0, to: 1)
            rig.mixer.releaseSolo()
            #expect(rig.mixer.value(Param(id: ID.channelOn + 1, index: 1)) == 0)
        }
    }

    // MARK: Undo

    @Test func dragIsOneStep() async throws {
        try await withRig { rig in
            for level in [90, 80, 70] { rig.mixer.set(micLevel, level) }
            try await nextStep()
            rig.mixer.set(guitar, 0)
            rig.mixer.undo()
            #expect(rig.mixer.value(guitar) == 1 && rig.mixer.value(micLevel) == 70)
            rig.mixer.undo()
            #expect(rig.mixer.value(micLevel) == 100 && rig.link.last(micLevel) == 100 && !rig.mixer.canUndo)
            rig.mixer.redo()
            #expect(rig.mixer.value(micLevel) == 70 && rig.mixer.value(guitar) == 1 && rig.mixer.canRedo)
        }
    }

    @Test func undoTakesLinkedLinesAlong() async {
        await withRig { rig in
            rig.link.report([line(1): 90])
            rig.mixer.put(.master, 60)
            rig.mixer.undo()
            #expect((0..<4).map { rig.mixer.value(line($0)) } == [100, 90, 100, 100] && rig.mixer.value(main) == 100)
            #expect(!rig.mixer.canUndo)
        }
    }

    @Test func undoUnderSoloShowsOnRelease() async {
        await withRig { rig in
            rig.mixer.set(guitar, 0)
            rig.mixer.toggleSolo(mic, bus: 0)
            rig.mixer.undo()
            #expect(rig.mixer.value(guitar) == 0)
            rig.mixer.releaseSolo()
            #expect(rig.mixer.value(guitar) == 1)
        }
    }

    @Test func restoreIsOneUndoStep() async {
        await withRig { rig in
            let before = rig.mixer.values
            rig.mixer.restore([main: 40, micLevel: 10, guitar: 0, Param(id: ID.outputMute): 1], isUndoable: true)
            #expect(rig.mixer.value(main) == 40 && rig.mixer.value(guitar) == 0)
            #expect(rig.mixer.value(Param(id: ID.outputMute)) == 0)
            rig.mixer.undo()
            #expect(rig.mixer.values == before && !rig.mixer.canUndo)
        }
    }

    /// However soon it follows a drag, a recalled set is taken back on its own.
    @Test func restoreRightAfterADragIsItsOwnStep() async {
        await withRig { rig in
            rig.mixer.set(main, 60)
            rig.mixer.restore([main: 40], isUndoable: true)
            rig.mixer.undo()
            #expect(rig.mixer.value(main) == 60)
            rig.mixer.undo()
            #expect(rig.mixer.value(main) == 100)
        }
    }

    // MARK: Starting up

    @Test func rememberedLevelsGoBack() async {
        await withRig(settled: false) { rig in
            rig.remembered = [main: 40, micLevel: 30]
            rig.mixer.set(micLevel, 77)
            rig.mixer.finishSettling()
            #expect(rig.mixer.value(main) == 40 && rig.mixer.value(micLevel) == 77)
        }
    }

    @Test func restoreWhileSettlingBeatsOlderLevels() async {
        await withRig(settled: false) { rig in
            rig.remembered = [main: 40]
            rig.mixer.set(main, 30)
            rig.mixer.restore([main: 55, Param(id: ID.outputMute): 1])
            rig.mixer.finishSettling()
            #expect(rig.mixer.value(main) == 55)
            #expect(rig.mixer.value(Param(id: ID.outputMute)) == 0)
        }
    }

    @Test func nothingIsRememberedWhileSettling() async {
        await withRig(settled: false) { rig in
            rig.mixer.rememberLevels(now: true)
            #expect(rig.remembered.isEmpty)
        }
    }

    /// Just switched on, the device may hold anything: a layout or snapshot saved then must not pick that up.
    @Test func untrustedLevelsAreNeverSaved() async {
        await withRig(settled: false) { rig in
            #expect(rig.mixer.trustedLevels == nil)
            rig.remembered = [main: 40, micLevel: 30]
            rig.mixer.set(micLevel, 77)
            #expect(rig.mixer.trustedLevels == [main: 40, micLevel: 77])
            rig.link.disconnect()
            #expect(rig.mixer.trustedLevels == [main: 40, micLevel: 77])
        }
    }

    /// Volume down because it came up loud starts from the remembered level, not from the loud one.
    @Test func volumeKeyWhileSettlingStartsFromTheRememberedLevel() async {
        await withRig(settled: false) { rig in
            rig.remembered = [main: 60, Param(id: ID.lineLevel): 50]
            rig.mixer.nudgeMaster(up: false)
            #expect((55..<60).contains(rig.mixer.value(main)))
            rig.mixer.finishSettling()
            #expect((55..<60).contains(rig.mixer.value(main)))
            #expect((45..<50).contains(rig.mixer.value(Param(id: ID.lineLevel))))
        }
    }

    /// Muting a line the device already holds muted is still a choice.
    @Test func choiceMatchingTheDeviceSurvivesSettling() async {
        await withRig(settled: false) { rig in
            let mute = Param(id: ID.lineMute)
            rig.remembered = [mute: 0]
            rig.link.report([mute: 1])
            rig.mixer.set(mute, 1)
            rig.mixer.finishSettling()
            #expect(rig.mixer.value(mute) == 1)
        }
    }

    @Test func cutsGoOutBeforeBoosts() async {
        await withRig { rig in
            let lineMute = Param(id: ID.lineMute), send = Param(id: ID.channelOn)
            rig.mixer.set(lineMute, 1)
            rig.link.report([micLevel: 90])
            rig.link.sent = []
            rig.mixer.restore([main: 120, micLevel: 20, lineMute: 0, send: 0, Param(id: ID.channelPan): 5])
            let order = rig.link.sent.map(\.param)
            #expect(Set(order.prefix(2)) == [micLevel, send])
            #expect(order[2] == Param(id: ID.channelPan))
            #expect(Set(order.suffix(2)) == [main, lineMute])
        }
    }

    /// A move is saved a second late; losing the device within that second must not lose the move.
    @Test func moveJustBeforeUnpluggingIsKept() async throws {
        try await withRig { rig in
            rig.mixer.rememberLevels(now: true)
            rig.mixer.set(main, 60)
            rig.link.disconnect()
            try await holdPasses()
            rig.link.connect()
            rig.link.report([main: 20])
            rig.mixer.finishSettling()
            #expect(rig.mixer.value(main) == 60)
        }
    }

    @Test func disconnectedMixerIsInert() async {
        await withRig { rig in
            rig.link.disconnect()
            let before = rig.mixer.values
            rig.mixer.set(main, 1)
            rig.mixer.put(.master, 2)
            rig.mixer.put(.trim(0), 3)
            rig.mixer.toggleMasterMute()
            rig.mixer.toggleSolo(mic, bus: 0)
            rig.mixer.copyMix(from: 0, to: 1)
            rig.mixer.restore([main: 9])
            rig.mixer.undo()
            #expect(rig.mixer.values == before && rig.mixer.soloed.isEmpty && !rig.mixer.canUndo && !rig.mixer.isComplete)
            #expect(rig.link.messageCount == 0)
        }
    }

    @Test func completeOnlyOnceReported() async {
        await withRig(connected: false) { rig in
            #expect(!rig.mixer.isComplete)
            rig.link.connect()
            #expect(!rig.mixer.isComplete)
            rig.link.report(Rig.standard)
            #expect(rig.mixer.isComplete)
        }
    }

    /// Late answers must not drag a fader back while it is being moved.
    @Test func justMovedControlIgnoresLateAnswers() async throws {
        try await withRig { rig in
            rig.mixer.set(main, 60)
            rig.link.report([main: 100])
            #expect(rig.mixer.value(main) == 60)
            try await holdPasses()
            rig.link.report([main: 100])
            #expect(rig.mixer.value(main) == 100)
        }
    }

    @Test func lastAnswerInABatchWins() async {
        await withRig { rig in
            rig.link.onMessages?([Wire.set(main, 50), Wire.set(main, 100)])
            #expect(rig.mixer.value(main) == 100)
        }
    }

    // MARK: Master

    @Test func offsetsSurviveTheEndStops() async {
        await withRig { rig in
            rig.link.report([main: 100, line(0): 112, line(1): 88])
            rig.mixer.put(.master, 127)
            #expect(rig.mixer.value(line(0)) == 127)
            rig.mixer.put(.master, 0)
            #expect(rig.mixer.value(line(0)) == 0 && rig.mixer.value(line(1)) == 0)
            rig.mixer.put(.master, 100)
            #expect((0..<3).map { rig.mixer.value(line($0)) } == [112, 88, 100])
            rig.mixer.toggleLink(1)
            rig.mixer.put(.master, 90)
            #expect(rig.mixer.value(line(1)) == 88 && rig.mixer.value(line(0)) == 102)
        }
    }

    @Test func nudgeSteps() async {
        await withRig { rig in
            rig.mixer.nudgeMaster(up: true)
            #expect(rig.mixer.value(main) == 102)
            rig.mixer.nudgeMaster(up: false, isFine: true)
            #expect(rig.mixer.value(main) == 101)
            rig.mixer.put(.master, 20)
            rig.mixer.nudgeMaster(up: false)
            #expect(rig.mixer.value(main) == 19)
            rig.mixer.put(.master, 127)
            rig.mixer.nudgeMaster(up: true)
            #expect(rig.mixer.value(main) == 127)
        }
    }

    /// Volume down at silence must not make a sound.
    @Test func nudgingDownStaysAtSilence() async {
        await withRig { rig in
            rig.mixer.put(.master, 1)
            rig.mixer.nudgeMaster(up: false)
            #expect(rig.mixer.value(main) == 0)
            rig.mixer.nudgeMaster(up: false)
            #expect(rig.mixer.value(main) == 0)
            rig.mixer.nudgeMaster(up: true)
            #expect(rig.mixer.value(main) == 1)
        }
    }

    @Test func masterMuteTakesLinkedLines() async {
        await withRig { rig in
            rig.mixer.toggleLink(2)
            rig.mixer.toggleMasterMute()
            #expect(rig.mixer.value(Param(id: ID.outputMute)) == 1)
            #expect((0..<4).map { rig.mixer.value(Param(id: ID.lineMute + $0)) } == [1, 1, 0, 1])
            rig.mixer.toggleMasterMute()
            #expect((0..<4).allSatisfy { rig.mixer.value(Param(id: ID.lineMute + $0)) == 0 })
        }
    }

    // MARK: Surround

    @Test func trimsHoldUntilTheMixMoves() async throws {
        try await withRig { rig in
            rig.mixer.put(.trim(0), 100)
            rig.mixer.put(.trim(1), 71)
            #expect(rig.mixer.get(.trim(0)) == 100 && rig.mixer.get(.trim(1)) == 71)
            #expect(rig.mixer.value(Param(id: ID.busBalance)) < 0)
            try await holdPasses()
            rig.link.report([Param(id: ID.busLevel): 60, Param(id: ID.busBalance): 0])
            #expect(rig.mixer.get(.trim(0)) == 60 && rig.mixer.get(.trim(1)) == 60)
        }
    }

    @Test(arguments: [[9, 1, 2], [0, -1, 2], [0], []])
    func corruptSurroundSettingsFallBack(saved: [Int]) async {
        await withRig(prepare: { $0.set(saved, forKey: "surroundBuses") }) { rig in
            #expect(rig.mixer.surroundBuses == [0, 1, 2])
            rig.mixer.put(.trim(5), 80)
            #expect(rig.mixer.get(.trim(5)) == 80)
        }
    }

    // MARK: Insert effects

    @Test func twoAmpsAndOnePitchFix() async {
        await withRig { rig in
            #expect(rig.mixer.setInsert(.clean, input: 0, slot: 0) && rig.mixer.setInsert(.lead, input: 1, slot: 0))
            #expect(rig.mixer.value(Param(id: ID.insertPatch, index: 0)) == 17)
            #expect(rig.mixer.value(Param(id: ID.insertPatch, index: 1)) == 18)
            #expect(rig.mixer.value(Param(id: ID.ampType, index: 1)) == 2)
            #expect(!rig.mixer.canInsert(.drive, input: 2, slot: 0) && !rig.mixer.setInsert(.drive, input: 2, slot: 0))
            #expect(rig.mixer.insert(input: 2) == nil)
            #expect(rig.mixer.setInsert(.drive, input: 1, slot: 0))
            #expect(!rig.mixer.setInsert(.crunch, input: 1, slot: 1))
            #expect(rig.mixer.setInsert(.pitchFix, input: 1, slot: 1) && !rig.mixer.canInsert(.pitchFix, input: 3, slot: 0))
            #expect(rig.mixer.setInsert(.none, input: 0, slot: 0) && rig.mixer.setInsert(.clean, input: 2, slot: 0))
        }
    }

    @Test func oneOfAKindPerInput() async {
        await withRig { rig in
            #expect(rig.mixer.setInsert(.channelStrip, input: 4, slot: 1))
            #expect(rig.mixer.value(Param(id: ID.insertPatch + 1, index: 4)) == 5)
            #expect(!rig.mixer.setInsert(.channelStrip, input: 4, slot: 0) && rig.mixer.insert(input: 4) == .channelStrip)
        }
    }

    /// Codes 1, 2 and 4 are 48, 88.2 and 176.4 kHz.
    @Test(arguments: [(1, true, true), (2, true, false), (4, false, false)])
    func sampleRateLimitsEffects(code: Int, amps: Bool, pitch: Bool) async {
        await withRig { rig in
            rig.link.report([Param(id: ID.sampleRateCode): code])
            #expect(rig.mixer.canInsert(.clean, input: 0, slot: 0) == amps)
            #expect(rig.mixer.canInsert(.pitchFix, input: 0, slot: 0) == pitch)
            #expect(rig.mixer.canInsert(.channelStrip, input: 0, slot: 0))
        }
    }

    @Test func pitchFixSwitchFollowsItsSlot() async {
        await withRig { rig in
            let isOn = Param(id: ID.pitchFixOn)
            rig.mixer.setInsert(.pitchFix, input: 0, slot: 0)
            #expect(rig.mixer.value(isOn) == 1)
            rig.mixer.setInsertOn(false, input: 0, slot: 0)
            #expect(rig.mixer.value(isOn) == 0)
            rig.mixer.setInsertOn(true, input: 0, slot: 0)
            rig.mixer.setInsert(.channelStrip, input: 1, slot: 0)
            #expect(rig.mixer.value(isOn) == 1)
            rig.mixer.setInsert(.channelStrip, input: 0, slot: 0)
            #expect(rig.mixer.value(isOn) == 0 && rig.mixer.insert(input: 0) == .channelStrip)
        }
    }

    // MARK: Routing

    @Test func separateGivesACopyOfItsOwn() async {
        await withRig { rig in
            let phones = Param(id: ID.phonesSource)
            rig.link.report([micLevel: 42, Param(id: ID.busLevel): 81])
            #expect(rig.mixer.spareBus == 1 && rig.mixer.sharesSends(phones))
            rig.mixer.separate(phones)
            #expect(rig.mixer.value(phones) == 1 && !rig.mixer.sharesSends(phones) && rig.mixer.spareBus == 2)
            #expect(rig.mixer.value(Param(id: ID.channelLevel + 1, index: 0)) == 42)
            #expect(rig.mixer.value(Param(id: ID.busLevel + 1)) == 81)
            rig.mixer.undo()
            #expect(rig.mixer.value(phones) == 0 && !rig.mixer.canUndo)
        }
    }

    /// The loopback to the computer listens to the last mix, though no output is patched to it.
    @Test func mixFeedingTheComputerIsNotSpare() async {
        await withRig { rig in
            rig.link.report([Param(id: 72): 1, Param(id: 73): 2])
            #expect(rig.mixer.spareBus == 3)
            rig.link.report([Param(id: ID.streaming): 1])
            #expect(rig.mixer.spareBus == nil)
        }
    }
}
