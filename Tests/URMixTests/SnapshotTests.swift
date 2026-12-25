import Foundation
import Testing
@testable import URMix

@MainActor @Suite struct SnapshotTests {
    let main = Param(id: ID.mainLevel), mic = Param(id: ID.channelOn, index: 0), daw = Param(id: ID.dawOn)

    @Test func saveAndRecall() async throws {
        try await withRig { rig in
            let snapshots = Snapshots(mixer: rig.mixer, defaults: rig.defaults)
            rig.mixer.toggleSolo(mic, bus: 0)
            #expect(snapshots.save(name: "  Evening "))
            rig.mixer.releaseSolo()
            let saved = try #require(snapshots.all.first)
            #expect(saved.name == "Evening" && snapshots.current == saved.id)
            #expect(Mixer.levels(from: saved.levels)[daw] == 1)
            rig.link.report([main: 20])
            snapshots.recall(saved.id)
            #expect(rig.mixer.value(main) == 100 && rig.link.last(main) == 100)
            rig.mixer.undo()
            #expect(rig.mixer.value(main) == 20)
        }
    }

    @Test func updateRenameDelete() async {
        await withRig { rig in
            let snapshots = Snapshots(mixer: rig.mixer, defaults: rig.defaults)
            snapshots.save(name: "")
            snapshots.save(name: " ")
            #expect(snapshots.all.map(\.name) == ["Snapshot 1", "Snapshot 2"])
            let id = snapshots.all[0].id
            rig.mixer.set(main, 33)
            snapshots.update(id)
            #expect(Mixer.levels(from: snapshots.all[0].levels)[main] == 33 && snapshots.current == id)
            snapshots.rename(id, to: " Late ")
            snapshots.rename(id, to: "  ")
            #expect(snapshots.all[0].name == "Late" && snapshots.suggestedName == "Snapshot 1")
            #expect(Snapshots(mixer: rig.mixer, defaults: rig.defaults).all == snapshots.all)
            snapshots.delete(id)
            #expect(snapshots.current == nil && snapshots.all.map(\.name) == ["Snapshot 2"])
            #expect(Snapshots(mixer: rig.mixer, defaults: rig.defaults).all == snapshots.all)
        }
    }

    /// Before the device has answered, or once it is gone, there is nothing real to save.
    @Test func refusedWithoutADevice() async {
        await withRig { rig in
            let snapshots = Snapshots(mixer: rig.mixer, defaults: rig.defaults)
            snapshots.save(name: "Good")
            let good = snapshots.all
            rig.mixer.set(main, 20)
            rig.link.disconnect()
            #expect(!snapshots.save(name: "Bad"))
            snapshots.update(good[0].id)
            snapshots.recall(good[0].id)
            #expect(snapshots.all == good && rig.mixer.value(main) == 20)
        }
        await withRig(connected: false) { rig in
            rig.link.connect()
            #expect(!Snapshots(mixer: rig.mixer, defaults: rig.defaults).save(name: "Empty"))
        }
    }
}
