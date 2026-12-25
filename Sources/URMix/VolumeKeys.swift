import AppKit

/// Routes the keyboard volume keys to the interface while it is the system output.
@MainActor
enum VolumeKeys {
    private static weak var mixer: Mixer?
    private static var tap: CFMachPort?
    /// Keys whose press was taken here. Their repeats and release are taken too, whatever happens to the
    /// interface meanwhile, so the system never sees half a key press.
    private static var held: Set<Int> = []

    /// Returns false until the app is allowed under Privacy › Accessibility.
    @discardableResult
    static func start(_ mixer: Mixer, prompt: Bool = false) -> Bool {
        self.mixer = mixer
        guard tap == nil else { return true }
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary) else { return false }
        let systemDefined = CGEventMask(1 << 14)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: systemDefined, callback: { _, type, event, _ in VolumeKeys.handle(type, event) }, userInfo: nil
        ) else { return false }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// The tap is installed on the main run loop, so this already runs on the main thread.
    nonisolated private static func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        MainActor.assumeIsolated { consume(type, event) } ? nil : Unmanaged.passUnretained(event)
    }

    /// True when the key was ours and must not reach the system.
    private static func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type.rawValue == 14, let key = NSEvent(cgEvent: event), key.subtype.rawValue == 8 else { return false }
        let code = (key.data1 & 0xFFFF0000) >> 16
        let isDown = (key.data1 & 0xFF00) >> 8 == 0x0A
        let isRepeat = key.data1 & 1 == 1
        // 0 up, 1 down, 7 mute
        guard [0, 1, 7].contains(code) else { return false }
        guard isDown else { return held.remove(code) != nil }
        if isRepeat {
            guard held.contains(code) else { return false }
        } else {
            guard let mixer, mixer.connected, AudioDevice.interfaceIsOutput else {
                held.remove(code)
                return false
            }
            held.insert(code)
        }
        if let mixer, mixer.connected {
            // Held down, the volume keys keep stepping but mute switches once.
            if code == 7 {
                if !isRepeat { mixer.toggleMasterMute() }
            } else {
                // As with the system volume, Shift-Option makes the keys take the finest step.
                mixer.nudgeMaster(up: code == 0, isFine: event.flags.contains(.maskShift) && event.flags.contains(.maskAlternate))
            }
            VolumeHUD.shared.show(for: mixer)
        }
        return true
    }
}
