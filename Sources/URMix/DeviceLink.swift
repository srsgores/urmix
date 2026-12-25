import CoreMIDI
import Foundation

/// What the mixer needs from the hardware. Tests put a recorder in its place, so no test ever moves a real fader.
@MainActor protocol DeviceLink: AnyObject {
    var isConnected: Bool { get }
    /// Called whenever the device appears, is swapped for another, or goes away.
    var onConnectionChange: ((Bool) -> Void)? { get set }
    /// Called with each complete message from the device.
    var onMessages: (([[UInt8]]) -> Void)? { get set }
    func start()
    func send(_ messages: [[UInt8]])
    /// Waits until everything handed over so far has left.
    func flush()
}

/// The UR816C's hidden control port. All state lives on the main actor; CoreMIDI's threads only hand over bytes.
@MainActor
final class MidiLink: DeviceLink {
    var onConnectionChange: ((Bool) -> Void)?
    var onMessages: (([[UInt8]]) -> Void)?
    private(set) var isConnected = false

    private var client: MIDIClientRef = 0
    private var inPort: MIDIPortRef = 0
    private var outPort: MIDIPortRef = 0
    private var source: MIDIEndpointRef = 0
    private var destination: MIDIEndpointRef = 0
    private var incoming = SysExStream()
    private let sendQueue = DispatchQueue(label: "urmix.send")

    func start() {
        guard client == 0 else { return }
        MIDIClientCreateWithBlock("URMix" as CFString, &client) { [weak self] _ in
            DispatchQueue.main.async { self?.connect() }
        }
        MIDIOutputPortCreate(client, "out" as CFString, &outPort)
        MIDIInputPortCreateWithBlock(client, "in" as CFString, &inPort) { [weak self] list, _ in
            var bytes: [UInt8] = []
            forEachPacket(list) { bytes.append(contentsOf: $0) }
            DispatchQueue.main.async { [bytes] in self?.consume(bytes) }
        }
        connect()
    }

    func send(_ messages: [[UInt8]]) {
        let port = outPort, endpoint = destination
        guard endpoint != 0 else { return }
        sendQueue.async {
            for message in messages {
                var list = MIDIPacketList()
                let packet = MIDIPacketListInit(&list)
                // Control messages are under twenty bytes, so they always fit the list's built-in packet.
                MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, packet, 0, message.count, message)
                MIDISend(port, endpoint, &list)
                if messages.count > 1 { usleep(1500) }
            }
        }
    }

    func flush() {
        sendQueue.sync {}
    }

    private func consume(_ bytes: [UInt8]) {
        let messages = incoming.append(bytes)
        if !messages.isEmpty { onMessages?(messages) }
    }

    private func connect() {
        let found = Self.locate()
        guard found?.source ?? 0 != source || found?.destination ?? 0 != destination else { return }
        if source != 0 { MIDIPortDisconnectSource(inPort, source) }
        source = found?.source ?? 0
        destination = found?.destination ?? 0
        incoming = SysExStream()
        isConnected = found != nil
        if isConnected { MIDIPortConnectSource(inPort, source, nil) }
        onConnectionChange?(isConnected)
    }

    /// The Yamaha driver hides the control port: its endpoints exist only under unique ids built
    /// from the USB location: location | (model + 1) << 8 | (port + 1) << 4 | 1 (source) or 2 (destination).
    private static func locate() -> (source: MIDIEndpointRef, destination: MIDIEndpointRef)? {
        for deviceIndex in 0..<MIDIGetNumberOfDevices() {
            let device = MIDIGetDevice(deviceIndex)
            var owner: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(device, kMIDIPropertyDriverOwner, &owner)
            guard (owner?.takeRetainedValue() as String?)?.contains("yamaha") == true else { continue }
            var location: Int32 = 0
            MIDIObjectGetIntegerProperty(device, "USBLocationID" as CFString, &location)
            for model in 1...64 {
                let base = location | Int32(model << 8) | 0x10
                var source: MIDIObjectRef = 0, destination: MIDIObjectRef = 0
                var kind = MIDIObjectType.other
                guard MIDIObjectFindByUniqueID(base | 1, &source, &kind) == noErr, kind == .source,
                      MIDIObjectFindByUniqueID(base | 2, &destination, &kind) == noErr, kind == .destination
                else { continue }
                return (source, destination)
            }
        }
        return nil
    }
}

/// Calls `body` with the bytes of every packet. Reads past the 256-byte struct on purpose:
/// CoreMIDI packets are variable length.
func forEachPacket(_ list: UnsafePointer<MIDIPacketList>, _ body: (UnsafeRawBufferPointer) -> Void) {
    var packet = UnsafeRawPointer(list).advanced(by: 4).assumingMemoryBound(to: MIDIPacket.self)
    for _ in 0..<list.pointee.numPackets {
        let length = Int(packet.pointee.length)
        body(UnsafeRawBufferPointer(start: UnsafeRawPointer(packet).advanced(by: 10), count: length))
        packet = UnsafePointer(MIDIPacketNext(packet))
    }
}
