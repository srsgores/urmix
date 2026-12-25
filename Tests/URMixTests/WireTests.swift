import CoreAudio
import Testing
@testable import URMix

@Suite struct WireTests {
    /// Byte strings captured from the real UR816C.
    @Test func matchesDeviceCapture() {
        #expect(Wire.get(Param(id: 90)) == [0xF0, 0x43, 0x30, 0x3E, 0x14, 1, 1, 0, 0, 0x5A, 0, 0, 0, 0xF7])
        let reply: [UInt8] = [0xF0, 0x43, 0x10, 0x3E, 0x14, 1, 1, 0, 0, 0x5A, 0, 0, 0, 0, 0, 0, 0, 0x2C, 0xF7]
        #expect(Wire.set(Param(id: 90), 44) == reply)
        #expect(Wire.parse(reply)?.param == Param(id: 90))
        #expect(Wire.parse(reply)?.value == 44)
    }

    @Test func negativeAndWideValuesRoundTrip() {
        let parsed = Wire.parse(Wire.set(Param(id: 284, index: 1), -16))
        #expect(parsed?.param == Param(id: 284, index: 1))
        #expect(parsed?.value == -16)
    }

    @Test(arguments: [(103, 0.0), (127, 6.0), (44, -19.5), (1, -74.0)])
    func faderLaw(level: Int, decibels: Double) {
        #expect(Wire.decibels(level) == decibels)
        #expect(Wire.level(decibels: decibels) == level)
    }

    @Test func silenceIsLevelZero() {
        #expect(Wire.level(decibels: -.infinity) == 0)
    }

    @Test(arguments: 1...127)
    func positionInvertsTheFaderLaw(level: Int) {
        #expect(abs(Wire.position(decibels: Wire.decibels(level)) - Double(level) / 127) < 1e-9)
    }

    /// Slot values seen on the device: 7B 64 is -54.0 dB, 76 0A is the -127.0 floor.
    @Test func meterFrame() {
        #expect(Wire.meters([0xF0, 0x43, 0x10, 0x3E, 0x14, 2, 3, 0x7B, 0x64, 0x76, 0x0A, 0xF7]) == [-54, -127])
    }

    /// A line trimmed above Main keeps its offset, is held at the top, and comes back down with Main.
    @Test func linesFollowMainAtTheirOwnOffset() {
        #expect(Wire.follow(main: 79, offset: 3) == Wire.level(decibels: Wire.decibels(79) + 3))
        #expect(Wire.follow(main: 127, offset: 3) == 127)
        #expect(Wire.follow(main: 103, offset: 3) == Wire.level(decibels: 3))
        #expect(Wire.follow(main: 0, offset: 3) == 0)
    }

    /// 4.1 is 5.1 with the centre taken away; every layout keeps left and right on the first two channels.
    @Test func speakerLayouts() {
        #expect(SpeakerLayout.surround.labels[2] == kAudioChannelLabel_Center)
        #expect(SpeakerLayout.quad.labels[2] == kAudioChannelLabel_Unknown)
        #expect(SpeakerLayout.quad.labels[3...] == SpeakerLayout.surround.labels[3...])
        for layout in SpeakerLayout.allCases { #expect(Array(layout.labels[..<2]) == [kAudioChannelLabel_Left, kAudioChannelLabel_Right]) }
    }

    /// The device stops streaming meters unless this exact message keeps arriving.
    @Test func keepAliveMatchesDeviceCapture() {
        #expect(Wire.keepAlive == [0xF0, 0x43, 0x10, 0x3E, 0x14, 0x00, 0x04, 0x00, 0xF7])
    }
}
