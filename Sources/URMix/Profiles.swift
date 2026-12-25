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
        guard let device = AudioDevice.interface() else { return false }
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
    /// Whether the active layout was picked by hand, so that neither an app nor the fallback decided it.
    private(set) var isManual = false
    /// Bundle identifiers of every running app.
    private(set) var running: Set<String> = []
    private(set) var scenes: [SpeakerLayout: [Param: Int]] = [:]
    private(set) var apps: [AppEntry] = []

    @ObservationIgnored private let mixer: Mixer
    @ObservationIgnored private let defaults: UserDefaults
    /// The last automatic decision. A pick made by hand stands until this changes.
    @ObservationIgnored private var decided: Decision?

    /// The interface was away when the layout changed, so the Mac has not been told yet.
    @ObservationIgnored private var isLayoutPending = false

    /// Which app decides the layout, if any, and what it decides.
    struct Decision: Equatable {
        var app: String?
        var layout: SpeakerLayout
    }

    /// One running copy of an app.
    struct Instance {
        var process: pid_t
        var app: String
        var launched: Date?
    }

    init(mixer: Mixer, defaults: UserDefaults = .standard) {
        self.mixer = mixer
        self.defaults = defaults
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
        // Will-launch arrives before the app opens its audio, which is when the layout has to be in place. Did-launch
        // looks again, in case something else quit before the new app was listed as running.
        for name in [NSWorkspace.willLaunchApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let identifier = app?.bundleIdentifier, process = app?.processIdentifier
                let hasQuit = name == NSWorkspace.didTerminateApplicationNotification
                MainActor.assumeIsolated {
                    self?.follow(launching: hasQuit ? nil : identifier, quitting: hasQuit ? process : nil)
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
        running.contains(app.id)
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
        // With no app deciding, choosing here takes over from a pick made by hand, even when the choice is the same as before.
        if decided?.app == nil { decided = nil }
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
        // Not simply what the device holds: just switched on, or away, it knows nothing of the levels set here.
        guard let levels = mixer.trustedLevels else { return }
        scenes[active] = levels
        let encoded = Dictionary(uniqueKeysWithValues: scenes.map { layout, levels in
            (layout.rawValue, Mixer.triples(levels))
        })
        defaults.set(try? JSONEncoder().encode(encoded), forKey: "scenes")
    }

    /// A layout picked by hand. It stays until a different app, or a different layout for it, comes to decide.
    func apply(_ layout: SpeakerLayout) {
        guard layout != active else { return }
        // Picking what would have been chosen anyway hands the decision back.
        isManual = layout != decided?.layout
        cause = isManual ? nil : decided?.app
        change(to: layout)
    }

    /// Switches the speakers to a layout and brings back the levels it had when last in use.
    private func change(to layout: SpeakerLayout) {
        guard layout != active else { return }
        remember()
        active = layout
        defaults.set(layout.rawValue, forKey: "activeLayout")
        isLayoutPending = !layout.makeCurrent()
        deviceConnected()
        if let levels = scenes[layout] { mixer.restore(levels) }
    }

    /// Tells the Mac about a layout chosen while the interface was away. Its audio side can appear a moment after its MIDI side.
    func deviceConnected() {
        guard isLayoutPending else { return }
        Task {
            for _ in 0..<10 where isLayoutPending {
                isLayoutPending = !active.makeCurrent()
                if isLayoutPending { try? await Task.sleep(for: .seconds(1)) }
            }
        }
    }

    /// Bundle identifiers of what is running, most recently started first. Goes by process, so an app
    /// with a second copy open is still running after one of them quits.
    nonisolated static func identifiers(of instances: [Instance], quitting: pid_t? = nil) -> [String] {
        instances.filter { $0.process != quitting }
            .sorted { ($0.launched ?? .distantPast) > ($1.launched ?? .distantPast) }
            .map(\.app)
    }

    /// The most recently started running app with a layout decides; with none running, the fallback does.
    nonisolated static func decide(running: [String], assignments: [String: SpeakerLayout], fallback: SpeakerLayout) -> Decision {
        let app = running.first { assignments[$0] != nil }
        return Decision(app: app, layout: app.flatMap { assignments[$0] } ?? fallback)
    }

    /// Switches only when the decision itself has changed, so unrelated apps coming and going leave a pick made by hand alone.
    private func follow(launching: String? = nil, quitting: pid_t? = nil) {
        let instances = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap { app in
            app.bundleIdentifier.map { Instance(process: app.processIdentifier, app: $0, launched: app.launchDate) }
        }
        // Once listed with its start time, a new app takes its place in order, so of two starting together the later one decides.
        let isListed = instances.contains { $0.app == launching && $0.launched != nil }
        let identifiers = [isListed ? nil : launching].compactMap { $0 } + Self.identifiers(of: instances, quitting: quitting)
        if running != Set(identifiers) { running = Set(identifiers) }
        let decision = Self.decide(running: identifiers, assignments: assignments, fallback: fallback)
        guard decision != decided else { return }
        decided = decision
        cause = decision.app
        isManual = false
        change(to: decision.layout)
    }
}
