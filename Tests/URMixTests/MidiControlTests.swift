import Foundation
import Testing
@testable import URMix

@MainActor @Suite struct MidiControlTests {
    private let level = Control.param(Param(id: ID.mainLevel))

    /// On a fake device, connected to no controller.
    private func withControl(_ body: (MidiControl, Mixer, UserDefaults) -> Void) async {
        await withRig { rig in body(MidiControl(mixer: rig.mixer, defaults: rig.defaults, listens: false), rig.mixer, rig.defaults) }
    }

    @Test func readsMovements() {
        #expect(MidiControl.movement(0x93, 60, 100) == .press)
        #expect(MidiControl.movement(0x93, 60, 0) == nil)
        #expect(MidiControl.movement(0x83, 60, 64) == nil)
        #expect(MidiControl.movement(0xB0, 7, 127) == .position(1))
        #expect(MidiControl.movement(0xE0, 0, 0) == .position(0))
        #expect(MidiControl.movement(0xE0, 0x7F, 0x7F) == .position(1))
        #expect(MidiControl.movement(0xE0, 1, 0x40) == .position(8193.0 / 16383))
        #expect(MidiControl.movement(0xA0, 60, 100) == nil)
    }

    /// The last two are the knob that last moved the control: it may carry on until something else moves it.
    @Test(arguments: [
        (nil, 20, 80, false), (nil, 80, 80, true),
        (.init(position: 20), 40, 80, false), (.init(position: 70), 90, 80, true), (.init(position: 90), 70, 80, true),
        (.init(position: 80, left: 80), 95, 80, true), (.init(position: 80, left: 80), 95, 30, false),
    ] as [(MidiControl.Grip?, Int, Int, Bool)])
    func takesHoldOnlyOnReachingTheValue(grip: MidiControl.Grip?, incoming: Int, current: Int, holds: Bool) {
        let result = MidiControl.takesHold(grip, incoming: incoming, current: current)
        #expect(result == holds)
    }

    /// A finger on a motorised fader sends a note first, and the low byte of a pitch bend is not a control number.
    @Test func learnsAPitchBendFader() async {
        await withControl { midi, mixer, defaults in
            midi.learning = level
            midi.handle(source: "Desk", 0x90, 104, 127)
            #expect(midi.learning == level)
            midi.handle(source: "Desk", 0xE2, 33, 10)
            #expect(midi.learning == nil)
            #expect(midi.bindings == ["Desk|224|2|0": level])
            midi.handle(source: "Desk", 0xE2, 0x7F, 0x7F)
            #expect(mixer.get(level) == 127)
            midi.handle(source: "Other", 0xE2, 0, 0)
            #expect(mixer.get(level) == 127)
            #expect(MidiControl(mixer: mixer, defaults: defaults, listens: false).bindings == midi.bindings)
        }
    }

    @Test func pickUpKeepsTheLevelFromJumping() async {
        await withControl { midi, mixer, defaults in
            mixer.put(level, 80)
            midi.learning = level
            midi.handle(source: "Knobs", 0xB0, 7, 20)
            #expect(midi.bindings == ["Knobs|176|0|7": level])
            #expect(!midi.picksUp)
            midi.picksUp = true
            #expect(defaults.bool(forKey: "picksUp"))
            midi.handle(source: "Knobs", 0xB0, 7, 30)
            #expect(mixer.get(level) == 80)
            midi.handle(source: "Knobs", 0xB0, 7, 82)
            #expect(mixer.get(level) == 82)
            midi.handle(source: "Knobs", 0xB0, 7, 100)
            #expect(mixer.get(level) == 100)
            // Unplugged, turned down and plugged back in.
            midi.letGo(source: "Knobs")
            midi.handle(source: "Knobs", 0xB0, 7, 10)
            #expect(mixer.get(level) == 100)
            midi.handle(source: "Knobs", 0xB0, 7, 100)
            mixer.put(level, 40)
            midi.handle(source: "Knobs", 0xB0, 7, 101)
            #expect(mixer.get(level) == 40)
            midi.picksUp = false
            midi.handle(source: "Knobs", 0xB0, 7, 102)
            #expect(mixer.get(level) == 102)
        }
    }
}
