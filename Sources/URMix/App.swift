import ServiceManagement
import SwiftUI

/// Opening the app again while it runs in the menu bar brings the mixer window back.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var mixer: Mixer?
    static weak var profiles: Profiles?
    private var termination: DispatchSourceSignal?

    /// `pkill`, as build-app.sh uses, must quit as properly as the menu does: solo released, levels remembered.
    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            // An open alert would otherwise refuse, and the signal comes only once.
            for window in NSApp.windows { window.attachedSheet?.preventsApplicationTerminationWhenModal = false }
            NSApp.terminate(nil)
        }
        source.resume()
        termination = source
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Solo first, so nothing below can store its mutes.
        Self.mixer?.releaseSolo()
        Self.profiles?.remember()
        Self.mixer?.rememberLevels(now: true)
        Self.mixer?.flush()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        sender.windows.first { $0.identifier?.rawValue.contains("mixer") == true }?.makeKeyAndOrderFront(nil)
        return true
    }
}

/// Decides, from which windows are on screen, how closely the device is followed and whether spectra are captured.
@MainActor
final class WindowWatch {
    private let mixer: Mixer
    private let capture: Capture
    private var isCapturing = false

    init(mixer: Mixer, capture: Capture) {
        self.mixer = mixer
        self.capture = capture
    }

    /// `closing` still counts as on screen while its notification goes out, so it is left out here.
    func update(closing: NSWindow?) {
        let isShown = { (id: String) in
            NSApp.windows.contains {
                $0 !== closing && $0.identifier?.rawValue.contains(id) == true && $0.occlusionState.contains(.visible)
            }
        }
        // Only the mixer window draws spectra; the matrix just needs fresh values.
        let showsMixer = isShown("mixer")
        mixer.showsMeters = showsMixer
        mixer.isVisible = showsMixer || isShown("matrix")
        guard showsMixer != isCapturing else { return }
        isCapturing = showsMixer
        capture.setRunning(showsMixer)
    }
}

/// The Mixer menu. It reads nothing that moves with a fader, so it is not rebuilt during a drag.
struct MixerMenuItems: View {
    let mixer: Mixer
    let snapshots: Snapshots

    var body: some View {
        Group {
            Button("Mute") { mixer.toggleMasterMute() }
            Button("Dim") { mixer.toggle(Param(id: ID.outputDim)) }
            Button("Clear Solo") { mixer.releaseSolo() }.disabled(mixer.soloed.isEmpty)
            Divider()
            SnapshotSaveItems(snapshots: snapshots, hasShortcuts: true)
            if !snapshots.all.isEmpty { Divider() }
            SnapshotItems(snapshots: snapshots, hasShortcuts: true)
        }
        .disabled(!mixer.connected)
    }
}

/// The menu bar commands. Undo and Redo stay enabled whatever the mixer's history, since they also serve text fields.
struct MixerCommands: Commands {
    let mixer: Mixer
    let snapshots: Snapshots

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { if let text = Self.editedText { text.undo() } else { mixer.undo() } }
                .keyboardShortcut("z")
            Button("Redo") { if let text = Self.editedText { text.redo() } else { mixer.redo() } }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandMenu("Mixer") {
            MixerMenuItems(mixer: mixer, snapshots: snapshots)
        }
    }

    /// The undo manager of the name being typed, if any: there, Undo means the typing and not the mixer.
    private static var editedText: UndoManager? {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.undoManager
    }
}

@main
struct URMixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var mixer: Mixer
    @State private var midi: MidiControl
    @State private var live: Live
    @State private var profiles: Profiles
    @State private var snapshots: Snapshots
    private let capture: Capture

    init() {
        let live = Live()
        let mixer = Mixer(live: live)
        _live = State(initialValue: live)
        _mixer = State(initialValue: mixer)
        let profiles = Profiles(mixer: mixer)
        _profiles = State(initialValue: profiles)
        AppDelegate.profiles = profiles
        _snapshots = State(initialValue: Snapshots(mixer: mixer))
        // Levels can only be put back at startup if URMix is there to do it, so it opens at login unless switched off.
        if !UserDefaults.standard.bool(forKey: "loginItemOffered") {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "loginItemOffered")
        }
        _midi = State(initialValue: MidiControl(mixer: mixer))
        let capture = Capture(live: live)
        self.capture = capture
        VolumeKeys.start(mixer)
        AppDelegate.mixer = mixer
        mixer.whenConnectionChanges = {
            capture.deviceChanged(isConnected: $0)
            if $0 { profiles.deviceConnected() }
        }
        // Meters, spectra and fast polling run only while a window that shows them is actually on screen.
        let watch = WindowWatch(mixer: mixer, capture: capture)
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    watch.update(closing: name == NSWindow.willCloseNotification ? notification.object as? NSWindow : nil)
                }
            }
        }
    }

    var body: some Scene {
        Window("URMix", id: "mixer") {
            MixerWindow().environment(mixer).environment(midi).environment(live).environment(snapshots)
        }
        .defaultSize(width: 1180, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands { MixerCommands(mixer: mixer, snapshots: snapshots) }
        Window("Apps", id: "apps") {
            AppsView().environment(profiles).environment(mixer)
        }
        .defaultSize(width: 520, height: 640)
        .windowStyle(.hiddenTitleBar)
        Window("Matrix", id: "matrix") {
            MatrixView().environment(mixer)
        }
        .defaultSize(width: 520, height: 860)
        .windowStyle(.hiddenTitleBar)
        MenuBarExtra("URMix", systemImage: "slider.vertical.3") {
            MenuPanel().environment(mixer).environment(profiles).environment(snapshots)
        }
        .menuBarExtraStyle(.window)
    }
}
