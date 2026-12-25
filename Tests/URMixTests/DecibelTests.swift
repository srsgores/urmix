import Testing
@testable import URMix

@Suite struct DecibelTests {
    @Test(arguments: [("-12", -12.0), ("−12.5", -12.5), ("-6 dB", -6.0), ("+3", 3.0), ("-3,5", -3.5), ("off", -Double.infinity), ("−∞", -Double.infinity)])
    func readsTypedLevels(text: String, decibels: Double) {
        #expect(parseDecibels(text) == decibels)
    }

    @Test(arguments: ["", "dB", "inf", "nan", "1e3", "0x10", "1,234.5", "loud"])
    func refusesAnythingElse(text: String) {
        #expect(parseDecibels(text) == nil)
    }
}
