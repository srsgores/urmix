import AppKit
import CoreAudio

/// Routes the keyboard volume keys to the interface while it is the system output.
@MainActor
enum VolumeKeys {
    private static weak var mixer: Mixer?
    private static var tap: CFMachPort?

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
        // 0 up, 1 down, 7 mute
        guard [0, 1, 7].contains(code), let mixer, mixer.connected, interfaceIsOutput() else { return false }
        if isDown {
            if code == 7 {
                mixer.toggleMasterMute()
            } else {
                // As with the system volume, Shift-Option makes the keys take the finest step.
                mixer.nudgeMaster(up: code == 0, isFine: event.flags.contains(.maskShift) && event.flags.contains(.maskAlternate))
            }
            VolumeHUD.shared.show(for: mixer)
        }
        return true
    }

    private static func interfaceIsOutput() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        address.mSelector = kAudioObjectPropertyName
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name)
        return (name?.takeRetainedValue() as String?)?.contains("UR816C") == true
    }
}
