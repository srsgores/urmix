import Foundation
import Testing
@testable import URMix

/// Only the decisions are tested: a whole Profiles would relabel the real speakers.
@Suite struct ProfilesTests {
    private let assignments: [String: SpeakerLayout] = ["game": .quad, "film": .surround]

    @Test func mostRecentAppWithALayoutDecides() {
        #expect(Profiles.decide(running: ["mail", "game", "film"], assignments: assignments, fallback: .stereo)
            == .init(app: "game", layout: .quad))
        #expect(Profiles.decide(running: ["mail"], assignments: assignments, fallback: .stereo) == .init(app: nil, layout: .stereo))
    }

    /// A pick made by hand stands for as long as the decision stays equal.
    @Test func onlyWhatMattersChangesTheDecision() {
        let before = Profiles.decide(running: ["game"], assignments: assignments, fallback: .stereo)
        #expect(Profiles.decide(running: ["mail", "game"], assignments: assignments, fallback: .stereo) == before)
        #expect(Profiles.decide(running: ["game"], assignments: assignments, fallback: .surround) == before)
        #expect(Profiles.decide(running: ["film", "game"], assignments: assignments, fallback: .stereo) != before)
        #expect(Profiles.decide(running: ["game"], assignments: ["game": .stereo], fallback: .stereo) != before)
        #expect(Profiles.decide(running: [], assignments: assignments, fallback: .quad) != before)
    }

    @Test func secondCopyKeepsAnAppRunning() {
        let instances = [Profiles.Instance(process: 1, app: "game", launched: Date(timeIntervalSince1970: 10)),
                         Profiles.Instance(process: 2, app: "mail", launched: nil),
                         Profiles.Instance(process: 3, app: "game", launched: Date(timeIntervalSince1970: 20)),
                         Profiles.Instance(process: 4, app: "film", launched: Date(timeIntervalSince1970: 15))]
        #expect(Profiles.identifiers(of: instances) == ["game", "film", "game", "mail"])
        #expect(Profiles.identifiers(of: instances, quitting: 3) == ["film", "game", "mail"])
        #expect(Profiles.identifiers(of: instances, quitting: 4) == ["game", "game", "mail"])
    }
}
