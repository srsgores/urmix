import SwiftUI

/// The saved snapshots as menu items, with the one in use ticked. Shared by the toolbar, the menu bar panel and the Mixer menu.
struct SnapshotItems: View {
    let snapshots: Snapshots
    /// ⌘1 to ⌘9 for the first nine. Only the Mixer menu claims them, so each key has one owner.
    var hasShortcuts = false

    var body: some View {
        ForEach(Array(snapshots.all.enumerated()), id: \.element.id) { index, snapshot in
            let key = hasShortcuts && index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)"))) : nil
            Toggle(snapshot.name, isOn: Binding(get: { snapshots.current == snapshot.id }, set: { _ in snapshots.recall(snapshot.id) }))
                .keyboardShortcut(key)
        }
    }
}

/// Save and update, named after what they will touch.
struct SnapshotSaveItems: View {
    let snapshots: Snapshots
    var hasShortcuts = false

    var body: some View {
        let current = snapshots.all.first { $0.id == snapshots.current }
        Button("Save New Snapshot") { snapshots.save(name: snapshots.suggestedName) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("s") : nil)
        if let current {
            Button("Update “\(current.name)”") { snapshots.update(current.id) }
                .keyboardShortcut(hasShortcuts ? KeyboardShortcut("s", modifiers: [.command, .option]) : nil)
        }
    }
}

/// Toolbar menu to recall, save, rename and delete snapshots.
struct SnapshotsMenu: View {
    @Environment(Mixer.self) private var mixer
    @Environment(Snapshots.self) private var snapshots
    @State private var renaming: Snapshot?
    @State private var deleting: Snapshot?
    @State private var draft = ""

    var body: some View {
        let current = snapshots.all.first { $0.id == snapshots.current }
        Menu {
            SnapshotItems(snapshots: snapshots)
            if !snapshots.all.isEmpty { Divider() }
            SnapshotSaveItems(snapshots: snapshots)
            if !snapshots.all.isEmpty {
                Divider()
                Menu("Rename") {
                    ForEach(snapshots.all) { snapshot in
                        Button(snapshot.name) {
                            draft = snapshot.name
                            renaming = snapshot
                        }
                    }
                }
                Menu("Delete") {
                    ForEach(snapshots.all) { snapshot in Button(snapshot.name) { deleting = snapshot } }
                }
            }
        } label: {
            Label(Self.shortened(current?.name ?? "Snapshots"), systemImage: "camera")
                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.text)
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(.glass).buttonBorderShape(.roundedRectangle(radius: 9))
        .fixedSize()
        .disabled(!mixer.connected)
        .help("Recall Or Save The Whole Mixer (⌘S Saves, ⌘1 To ⌘9 Recall)")
        .alert("Rename Snapshot", isPresented: isPresented($renaming), presenting: renaming) { snapshot in
            TextField("Name", text: $draft)
            Button("Rename") { snapshots.rename(snapshot.id, to: draft) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete Snapshot?", isPresented: isPresented($deleting), presenting: deleting) { snapshot in
            Button("Delete", role: .destructive) { snapshots.delete(snapshot.id) }
        } message: { snapshot in
            Text("“\(snapshot.name)” will be gone for good. The mixer stays as it is.")
        }
    }

    /// A long name must not push the rest of the toolbar out of the window, nor stretch the menu bar panel.
    static func shortened(_ name: String) -> String {
        name.count > 18 ? name.prefix(17) + "…" : name
    }

    private func isPresented(_ snapshot: Binding<Snapshot?>) -> Binding<Bool> {
        Binding(get: { snapshot.wrappedValue != nil }, set: { if !$0 { snapshot.wrappedValue = nil } })
    }
}
