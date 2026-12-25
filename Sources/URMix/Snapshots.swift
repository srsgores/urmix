import Foundation
import Observation

/// A named copy of every send, pan, switch, routing and output level.
struct Snapshot: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var levels: [[Int]]
    var savedAt = Date()
}

@MainActor @Observable
final class Snapshots {
    private(set) var all: [Snapshot] = []
    /// The snapshot last recalled or saved, so it can be updated in one click.
    private(set) var current: UUID?

    @ObservationIgnored private let mixer: Mixer
    @ObservationIgnored private let defaults: UserDefaults

    init(mixer: Mixer, defaults: UserDefaults = .standard) {
        self.mixer = mixer
        self.defaults = defaults
        if let data = defaults.data(forKey: "snapshots"), let saved = try? JSONDecoder().decode([Snapshot].self, from: data) { all = saved }
    }

    /// The next free "Snapshot N".
    var suggestedName: String {
        let taken = Set(all.map(\.name))
        return (1...).lazy.map { "Snapshot \($0)" }.first { !taken.contains($0) }!
    }

    /// Saves the mixer as it is now. Returns false before the device has reported in: there is nothing real to save.
    @discardableResult
    func save(name: String) -> Bool {
        guard mixer.connected, let levels = mixer.trustedLevels else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapshot = Snapshot(name: trimmed.isEmpty ? suggestedName : trimmed, levels: Mixer.triples(levels))
        all.append(snapshot)
        current = snapshot.id
        store()
        return true
    }

    /// Can be taken back with Undo.
    func recall(_ id: UUID) {
        guard mixer.connected, let snapshot = all.first(where: { $0.id == id }) else { return }
        mixer.restore(Mixer.levels(from: snapshot.levels), isUndoable: true)
        current = id
    }

    func update(_ id: UUID) {
        guard mixer.connected, let levels = mixer.trustedLevels, let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].levels = Mixer.triples(levels)
        all[index].savedAt = Date()
        current = id
        store()
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].name = trimmed
        store()
    }

    func delete(_ id: UUID) {
        all.removeAll { $0.id == id }
        if current == id { current = nil }
        store()
    }

    private func store() {
        defaults.set(try? JSONEncoder().encode(all), forKey: "snapshots")
    }
}
