import ServiceManagement
import SwiftUI

/// Opening the app again while it runs in the menu bar brings the mixer window back.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var mixer: Mixer?
    static weak var profiles: Profiles?

    func applicationWillTerminate(_ notification: Notification) {
        Self.profiles?.remember()
        Self.mixer?.rememberLevels(now: true)
        Self.mixer?.releaseSolo()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        sender.windows.first { $0.identifier?.rawValue.contains("mixer") == true }?.makeKeyAndOrderFront(nil)
        return true
    }
}

@main
struct URMixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var mixer: Mixer
    @State private var midi: MidiControl
    @State private var live: Live
    @State private var profiles: Profiles
    private let capture: Capture

    init() {
        let live = Live()
        let mixer = Mixer(live: live)
        _live = State(initialValue: live)
        _mixer = State(initialValue: mixer)
        let profiles = Profiles(mixer: mixer)
        _profiles = State(initialValue: profiles)
        AppDelegate.profiles = profiles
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
        // Meters, spectra and fast polling run only while the mixer window is actually on screen.
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    let closing = name == NSWindow.willCloseNotification ? notification.object as? NSWindow : nil
                    let isVisible = NSApp.windows.contains {
                        $0 !== closing && $0.identifier?.rawValue.contains("mixer") == true && $0.occlusionState.contains(.visible)
                    }
                    guard isVisible != mixer.isVisible else { return }
                    mixer.isVisible = isVisible
                    capture.setRunning(isVisible)
                }
            }
        }
    }

    var body: some Scene {
        Window("URMix", id: "mixer") {
            MixerWindow().environment(mixer).environment(midi).environment(live)
        }
        .defaultSize(width: 1180, height: 820)
        .windowStyle(.hiddenTitleBar)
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
            MenuPanel().environment(mixer).environment(midi)
        }
        .menuBarExtraStyle(.window)
    }
}
