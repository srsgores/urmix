import AppKit
import CoreAudio
import CoreServices
import Observation

/// How the Mac is told the speakers are arranged. Apps that ask render for it, so a 5.1 game
/// mixes its centre channel into the fronts itself when the layout says there is no centre.
enum SpeakerLayout: String, CaseIterable, Codable {
    case surround = "5.1", quad = "4.1", stereo = "Stereo"

    /// One label per device channel, in the system's order: L R C LFE Ls Rs.
    var labels: [AudioChannelLabel] {
        switch self {
        case .surround:
            [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center, kAudioChannelLabel_LFEScreen,
             kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround]
        case .quad:
            [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Unknown, kAudioChannelLabel_LFEScreen,
             kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround]
        case .stereo:
            [kAudioChannelLabel_Left, kAudioChannelLabel_Right]
        }
    }

    /// Where the speakers stand around the listener, as fractions of a square with the front at the top.
    /// The system symbol set has nothing that tells 5.1 from 4.1, so the glyphs are drawn from these.
    var speakers: [CGPoint] {
        let fronts = [CGPoint(x: 0.14, y: 0.2), CGPoint(x: 0.86, y: 0.2)]
        let rears = [CGPoint(x: 0.14, y: 0.86), CGPoint(x: 0.86, y: 0.86)]
        switch self {
        case .surround: return fronts + [CGPoint(x: 0.5, y: 0.1)] + rears
        case .quad: return fronts + rears
        case .stereo: return fronts
        }
    }

    var hasSubwoofer: Bool { self != .stereo }

    /// Writes the layout as the interface's speaker configuration, as Audio MIDI Setup would.
    @discardableResult
    func makeCurrent() -> Bool {
        guard let device = Self.interface() else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyPreferredChannelLayout,
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return false }
        // Read what is there to learn how many channels the device has, then relabel them in place.
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return false }
        // The layout ends in a variable-length list of channel descriptions.
        let count = Int(raw.assumingMemoryBound(to: AudioChannelLayout.self).pointee.mNumberChannelDescriptions)
        guard count >= labels.count, let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions) else { return false }
        let descriptions = UnsafeMutableBufferPointer(start: raw.advanced(by: offset).assumingMemoryBound(to: AudioChannelDescription.self),
                                                      count: count)
        for channel in descriptions.indices {
            descriptions[channel].mChannelLabel = channel < labels.count ? labels[channel] : kAudioChannelLabel_Unknown
        }
        return AudioObjectSetPropertyData(device, &address, 0, nil, size, raw) == noErr
    }

    /// The interface's main playback device: the one whose name ends in "DAW".
    private static func interface() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices)
        address.mSelector = kAudioObjectPropertyName
        return devices.first { device in
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            AudioObjectGetPropertyData(device, &address, 0, nil, &nameSize, &name)
            return (name?.takeRetainedValue() as String?)?.contains("UR816C DAW") == true
        }
    }
}

/// An installed or running app that can be given a speaker layout.
struct AppEntry: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let lastUsed: Date?

    /// Apps in the usual places, most recently used first; never-used ones follow by name.
    static func installed() -> [AppEntry] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folders = [URL(filePath: "/Applications"), home.appending(path: "Applications"),
                       home.appending(path: "Library/Application Support/Steam/steamapps/common")]
        var found: [String: AppEntry] = [:]
        for folder in folders {
            let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let url = walker?.nextObject() as? URL {
                if (walker?.level ?? 0) >= 3 { walker?.skipDescendants() }
                guard url.pathExtension == "app", let identifier = Bundle(url: url)?.bundleIdentifier, found[identifier] == nil else { continue }
                let used = MDItemCreateWithURL(nil, url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
                found[identifier] = AppEntry(id: identifier, name: url.deletingPathExtension().lastPathComponent, path: url.path, lastUsed: used)
            }
        }
        return found.values.sorted {
            ($0.lastUsed ?? .distantPast, $1.name.lowercased()) > ($1.lastUsed ?? .distantPast, $0.name.lowercased())
        }
    }
}

/// Remembers a speaker layout per app and a set of mixer levels per layout, and switches both
/// when an app with a layout starts or quits.
@MainActor @Observable
final class Profiles {
    private(set) var assignments: [String: SpeakerLayout]
    /// The layout for every app without one of its own.
    private(set) var fallback: SpeakerLayout
    private(set) var active: SpeakerLayout
    /// The running app the active layout is on account of, by bundle identifier, if any.
    private(set) var cause: String?
    private(set) var scenes: [SpeakerLayout: [Param: Int]] = [:]
    private(set) var apps: [AppEntry] = []

    @ObservationIgnored private let mixer: Mixer
    @ObservationIgnored private let defaults = UserDefaults.standard

    init(mixer: Mixer) {
        self.mixer = mixer
        assignments = (defaults.dictionary(forKey: "layouts") as? [String: String] ?? [:]).compactMapValues(SpeakerLayout.init)
        fallback = defaults.string(forKey: "fallbackLayout").flatMap(SpeakerLayout.init) ?? .surround
        active = defaults.string(forKey: "activeLayout").flatMap(SpeakerLayout.init) ?? .surround
        if let data = defaults.data(forKey: "scenes"), let saved = try? JSONDecoder().decode([String: [[Int]]].self, from: data) {
            for (name, triples) in saved {
                guard let layout = SpeakerLayout(rawValue: name) else { continue }
                scenes[layout] = Mixer.levels(from: triples)
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        // Will-launch arrives before the app opens its audio, which is when the layout has to be in place.
        for name in [NSWorkspace.willLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let identifier = app?.bundleIdentifier
                MainActor.assumeIsolated {
                    self?.follow(launching: name == NSWorkspace.willLaunchApplicationNotification ? identifier : nil, quitting:
                        name == NSWorkspace.didTerminateApplicationNotification ? identifier : nil)
                }
            }
        }
        follow()
    }

    func loadApps() {
        Task {
            let installed = await Task.detached { AppEntry.installed() }.value
            // Apps that already have a layout lead, so what has been set up is never buried in the list.
            apps = installed.filter { assignments[$0.id] != nil } + installed.filter { assignments[$0.id] == nil }
        }
    }

    func isRunning(_ app: AppEntry) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == app.id }
    }

    /// Clicking the layout an app already has takes it away again.
    func assign(_ layout: SpeakerLayout, to app: AppEntry) {
        assignments[app.id] = assignments[app.id] == layout ? nil : layout
        defaults.set(assignments.mapValues(\.rawValue), forKey: "layouts")
        follow()
    }

    func setFallback(_ layout: SpeakerLayout) {
        fallback = layout
        defaults.set(layout.rawValue, forKey: "fallbackLayout")
        follow()
    }

    /// The output levels a layout holds, Main first: live for the one in use, remembered for the others.
    func outputLevels(for layout: SpeakerLayout) -> [Int] {
        (ID.mainLevel..<ID.lineLevel + Mixer.lines).map { id in
            layout == active ? mixer.value(Param(id: id)) : scenes[layout]?[Param(id: id)] ?? mixer.value(Param(id: id))
        }
    }

    /// Each layout keeps the mixer as it was when last in use; nothing has to be saved by hand.
    /// Called when leaving a layout and when the app quits.
    func remember() {
        let levels = mixer.levels()
        // Before the device has answered there is nothing real to remember.
        guard mixer.connected, levels.count > 100 else { return }
        scenes[active] = levels
        let encoded = Dictionary(uniqueKeysWithValues: scenes.map { layout, levels in
            (layout.rawValue, Mixer.triples(levels))
        })
        defaults.set(try? JSONEncoder().encode(encoded), forKey: "scenes")
    }

    /// Switches the speakers to a layout and brings back the levels it had when last in use.
    func apply(_ layout: SpeakerLayout, cause: String? = nil) {
        guard layout != active else { return }
        remember()
        active = layout
        self.cause = cause
        defaults.set(layout.rawValue, forKey: "activeLayout")
        layout.makeCurrent()
        if let levels = scenes[layout] { mixer.restore(levels) }
    }

    /// The most recently started running app with a layout decides; with none running, the fallback does.
    private func follow(launching: String? = nil, quitting: String? = nil) {
        let running = NSWorkspace.shared.runningApplications
            .sorted { ($0.launchDate ?? .distantPast) > ($1.launchDate ?? .distantPast) }
            .compactMap(\.bundleIdentifier).filter { $0 != quitting }
        let deciding = ([launching].compactMap { $0 } + running).first { assignments[$0] != nil }
        let layout = deciding.flatMap { assignments[$0] } ?? fallback
        apply(layout, cause: deciding)
        cause = deciding
    }
}
