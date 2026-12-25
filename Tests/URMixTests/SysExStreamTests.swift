import Testing
@testable import URMix

@Suite struct SysExStreamTests {
    let first = Wire.set(Param(id: 90), 44), second = Wire.set(Param(id: 91, index: 2), -5)

    @Test func splitAnywhere() {
        for cut in 0...first.count {
            var stream = SysExStream()
            let messages = stream.append(Array(first[..<cut])) + stream.append(first[cut...] + second)
            #expect(messages == [first, second])
        }
    }

    @Test func junkBeforeTheStartIsDropped() {
        var stream = SysExStream()
        #expect(stream.append([0x12, 0x34, 0xF7, 0x01] + first) == [first])
    }

    /// Cut short by a new start mark or by an ordinary MIDI message, a message is lost alone.
    @Test func truncatedMessageDoesNotSpoilTheNext() {
        var stream = SysExStream()
        #expect(stream.append(Array(first[..<9]) + second) == [second])
        #expect(stream.append(first[..<9] + [0x90, 0x40, 0x7F, 0xF7]) == [])
        #expect(stream.append(second) == [second])
    }

    @Test func realTimeBytesInsideAreSkipped() {
        var stream = SysExStream()
        #expect(stream.append(first[..<7] + [0xF8, 0xFE] + first[7...]) == [first])
    }
}
