import CoreMIDI
import Foundation

public struct MIDIEndpointInfo: Identifiable, Hashable {
    /// CoreMIDI unique ID; stable across launches, so it can be saved in preferences.
    public let id: Int32
    public let name: String
    let ref: MIDIEndpointRef
}

/// Thin CoreMIDI wrapper for SysEx work: one input, one output, whole messages.
/// All callbacks are delivered on the main queue.
public final class MIDIManager {
    /// A complete F0…F7 message arrived.
    public var onSysEx: (([UInt8]) -> Void)?
    /// Bytes received so far for the message currently arriving.
    public var onProgress: ((Int) -> Void)?
    /// Devices were plugged in or removed.
    public var onSetupChanged: (() -> Void)?

    private var client = MIDIClientRef()
    private var inPort = MIDIPortRef()
    private var source: MIDIEndpointRef = 0
    private var destination: MIDIEndpointRef = 0

    // Touched only on CoreMIDI's read thread.
    private var incoming = [UInt8]()
    private var inSysEx = false
    private var lastReported = 0

    public init() {
        MIDIClientCreateWithBlock("Wavestation Editor" as CFString, &client) { [weak self] notification in
            if notification.pointee.messageID == .msgSetupChanged {
                DispatchQueue.main.async { self?.onSetupChanged?() }
            }
        }
        // The event-list (UMP) input API; the packet-list one is deprecated.
        MIDIInputPortCreateWithProtocol(client, "Input" as CFString, ._1_0, &inPort) { [weak self] list, _ in
            self?.read(events: list)
        }
    }

    /// Unpacks Universal MIDI Packets back into a MIDI 1.0 byte stream.
    private func read(events list: UnsafePointer<MIDIEventList>) {
        // MIDIEventList is { protocol: Int32, numPackets: UInt32, packet[] } and
        // MIDIEventPacket is { timeStamp: UInt64, wordCount: UInt32, words[] },
        // 4-byte packed; the next packet starts right after the last word.
        var bytes = [UInt8]()
        let count = Int(list.pointee.numPackets)
        var packet = UnsafeRawPointer(list).advanced(by: 8)
        for _ in 0 ..< count {
            let wordCount = Int(packet.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            var index = 0
            while index < wordCount {
                let word = packet.loadUnaligned(fromByteOffset: 12 + index * 4, as: UInt32.self)
                let type = word >> 28
                let length: Int // words in this UMP
                switch type {
                case 0x0, 0x1, 0x2, 0x6, 0x7: length = 1
                case 0x3, 0x4, 0x8, 0x9, 0xA: length = 2
                case 0xB, 0xC: length = 3
                default: length = 4
                }
                let status = UInt8((word >> 16) & 0xFF)
                let data1 = UInt8((word >> 8) & 0x7F), data2 = UInt8(word & 0x7F)
                switch type {
                case 0x1: // system common and real-time
                    bytes.append(status)
                    if status == 0xF1 || status == 0xF3 { bytes.append(data1) }
                    if status == 0xF2 { bytes += [data1, data2] }
                case 0x2: // MIDI 1.0 channel voice
                    bytes += [status, data1]
                    if status & 0xF0 != 0xC0, status & 0xF0 != 0xD0 { bytes.append(data2) }
                case 0x3 where index + 1 < wordCount: // 7-bit SysEx, up to six bytes per packet
                    let second = packet.loadUnaligned(fromByteOffset: 12 + (index + 1) * 4, as: UInt32.self)
                    let position = (word >> 20) & 0xF // 0 complete, 1 start, 2 continue, 3 end
                    let size = min(Int((word >> 16) & 0xF), 6)
                    let payload = [data1, data2, UInt8((second >> 24) & 0x7F), UInt8((second >> 16) & 0x7F),
                                   UInt8((second >> 8) & 0x7F), UInt8(second & 0x7F)]
                    if position == 0 || position == 1 { bytes.append(0xF0) }
                    bytes += payload[0 ..< size]
                    if position == 0 || position == 3 { bytes.append(0xF7) }
                default:
                    break
                }
                index += length
            }
            packet = packet.advanced(by: 12 + wordCount * 4)
        }
        guard !bytes.isEmpty else { return }
        onRawBytes?(bytes)
        bytes.withUnsafeBytes { feed($0) }
        if onActivity != nil {
            let total = bytes.count
            DispatchQueue.main.async { [weak self] in self?.onActivity?(total) }
        }
    }

    deinit {
        if client != 0 { MIDIClientDispose(client) }
    }

    // MARK: Keys

    /// Which inputs are listened to for played notes.
    public enum KeyListening: Equatable {
        case off
        /// Every input the Mac has.
        case all
        /// The input with this unique ID.
        case one(Int32)
    }

    /// A note or controller message arrived on a listened input: the status
    /// byte, its two data bytes and when it arrived. Only note on, note off
    /// and controllers are passed on. Nothing is sent anywhere because of it.
    public var onKeyMessage: ((_ status: UInt8, _ data1: UInt8, _ data2: UInt8, _ time: Date) -> Void)?

    private var keyPort = MIDIPortRef()
    private var keySources = [MIDIEndpointRef]()

    /// Chooses the inputs to listen to for played notes. This is apart from
    /// the input chosen with `selectSource`, which is for the synth's answers;
    /// an input can serve as both. Call it again when devices come or go.
    public func listenForKeys(_ choice: KeyListening) {
        for source in keySources { MIDIPortDisconnectSource(keyPort, source) }
        keySources = []
        let wanted: [MIDIEndpointInfo]
        switch choice {
        case .off: wanted = []
        case .all: wanted = sources()
        case .one(let id): wanted = sources().filter { $0.id == id }
        }
        guard !wanted.isEmpty else { return }
        if keyPort == 0 {
            MIDIInputPortCreateWithProtocol(client, "Keys" as CFString, ._1_0, &keyPort) { [weak self] list, _ in
                self?.readKeys(events: list)
            }
        }
        for source in wanted where MIDIPortConnectSource(keyPort, source.ref, nil) == noErr {
            keySources.append(source.ref)
        }
    }

    /// Picks the notes and controllers out of a delivery; see `read(events:)`
    /// for the layout.
    private func readKeys(events list: UnsafePointer<MIDIEventList>) {
        var found = [(UInt8, UInt8, UInt8)]()
        let count = Int(list.pointee.numPackets)
        var packet = UnsafeRawPointer(list).advanced(by: 8)
        for _ in 0 ..< count {
            let wordCount = Int(packet.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            var index = 0
            while index < wordCount {
                let word = packet.loadUnaligned(fromByteOffset: 12 + index * 4, as: UInt32.self)
                let type = word >> 28
                let length: Int
                switch type {
                case 0x0, 0x1, 0x2, 0x6, 0x7: length = 1
                case 0x3, 0x4, 0x8, 0x9, 0xA: length = 2
                case 0xB, 0xC: length = 3
                default: length = 4
                }
                if type == 0x2 {
                    let status = UInt8((word >> 16) & 0xFF)
                    let kind = status & 0xF0
                    if kind == 0x80 || kind == 0x90 || kind == 0xB0 {
                        found.append((status, UInt8((word >> 8) & 0x7F), UInt8(word & 0x7F)))
                    }
                }
                index += length
            }
            packet = packet.advanced(by: 12 + wordCount * 4)
        }
        guard !found.isEmpty else { return }
        let time = Date()
        DispatchQueue.main.async { [weak self] in
            for (status, data1, data2) in found { self?.onKeyMessage?(status, data1, data2, time) }
        }
    }

    // MARK: Endpoints

    public func sources() -> [MIDIEndpointInfo] {
        (0 ..< MIDIGetNumberOfSources()).compactMap { Self.info(MIDIGetSource($0)) }
    }

    public func destinations() -> [MIDIEndpointInfo] {
        (0 ..< MIDIGetNumberOfDestinations()).compactMap { Self.info(MIDIGetDestination($0)) }
    }

    private static func info(_ ref: MIDIEndpointRef) -> MIDIEndpointInfo? {
        guard ref != 0 else { return nil }
        var uniqueID: Int32 = 0
        MIDIObjectGetIntegerProperty(ref, kMIDIPropertyUniqueID, &uniqueID)
        var cfName: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(ref, kMIDIPropertyDisplayName, &cfName)
        let name = cfName.map { $0.takeRetainedValue() as String } ?? "Unnamed port"
        return MIDIEndpointInfo(id: uniqueID, name: name, ref: ref)
    }

    /// Listens to the source with this unique ID; pass nil to stop listening.
    public func selectSource(_ id: Int32?) {
        if source != 0 { MIDIPortDisconnectSource(inPort, source) }
        source = sources().first { $0.id == id }?.ref ?? 0
        if source != 0 { MIDIPortConnectSource(inPort, source, nil) }
    }

    public func selectDestination(_ id: Int32?) {
        destination = destinations().first { $0.id == id }?.ref ?? 0
    }

    public var hasSource: Bool { source != 0 }
    public var hasDestination: Bool { destination != 0 }

    // MARK: Receiving

    /// Any MIDI bytes at all arrived (count of bytes in this delivery). Useful as
    /// an activity light and for diagnosing a silent connection.
    public var onActivity: ((Int) -> Void)?

    /// Calls `body` with the data bytes of every packet in a packet list.
    public static func forEachPacket(in list: UnsafePointer<MIDIPacketList>, _ body: (UnsafeRawBufferPointer) -> Void) {
        // MIDIPacketList is { UInt32 numPackets; MIDIPacket packet[] } and MIDIPacket
        // is { UInt64 timeStamp; UInt16 length; UInt8 data[] }, packed. Fields are
        // read by offset because copying a whole MIDIPacket would read 256 data bytes
        // whether or not the packet has them.
        let count = Int(list.pointee.numPackets)
        var packet = UnsafeRawPointer(list).advanced(by: 4).assumingMemoryBound(to: MIDIPacket.self)
        for _ in 0 ..< count {
            let raw = UnsafeRawPointer(packet)
            let length = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt16.self))
            body(UnsafeRawBufferPointer(start: raw.advanced(by: 10), count: length))
            packet = UnsafePointer(MIDIPacketNext(packet))
        }
    }

    /// Diagnostic tap: called on CoreMIDI's read thread with every raw delivery.
    public var onRawBytes: (([UInt8]) -> Void)?

    private func feed(_ bytes: UnsafeRawBufferPointer) {
        for byte in bytes {
            if byte == 0xF0 {
                incoming = [0xF0]
                inSysEx = true
                lastReported = 0
            } else if byte == 0xF7 {
                guard inSysEx else { continue }
                incoming.append(0xF7)
                let message = incoming
                incoming = []
                inSysEx = false
                DispatchQueue.main.async { [weak self] in self?.onSysEx?(message) }
            } else if byte >= 0xF8 {
                continue // real-time bytes may be interleaved with SysEx
            } else if byte >= 0x80 {
                inSysEx = false // any other status byte aborts the message
                incoming = []
            } else if inSysEx {
                incoming.append(byte)
            }
        }
        if inSysEx, incoming.count - lastReported >= 512 {
            lastReported = incoming.count
            let count = incoming.count
            DispatchQueue.main.async { [weak self] in self?.onProgress?(count) }
        }
    }

    // MARK: Sending

    private final class SendContext {
        let buffer: UnsafeMutablePointer<UInt8>
        let request: UnsafeMutablePointer<MIDISysexSendRequest>
        let completion: ((Bool) -> Void)?

        init(buffer: UnsafeMutablePointer<UInt8>, request: UnsafeMutablePointer<MIDISysexSendRequest>, completion: ((Bool) -> Void)?) {
            self.buffer = buffer
            self.request = request
            self.completion = completion
        }

        func free() {
            buffer.deallocate()
            request.deallocate()
        }
    }

    private var outPort = MIDIPortRef()

    /// With WS_MIDI_LOG set to a file path, every message sent is appended to
    /// that file (time, length, first bytes), for finding out what a session
    /// sent to the synth.
    private static let logURL = ProcessInfo.processInfo.environment["WS_MIDI_LOG"].map { URL(fileURLWithPath: $0) }
    private static let logStart = Date()
    private static func log(_ bytes: [UInt8]) {
        guard let logURL else { return }
        let head = bytes.prefix(24).map { String(format: "%02X", $0) }.joined(separator: " ")
        let text = bytes.count > 24 ? head + " …" : head
        let line = String(format: "%8.3f  %5d  %@\n", Date().timeIntervalSince(logStart), bytes.count, text)
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: logURL)
        }
    }

    /// Sends a short message (under 256 bytes) in one packet through an output
    /// port, the way ordinary MIDI apps send notes. A second route to the driver,
    /// kept for diagnostics.
    public func sendPacket(_ bytes: [UInt8]) throws {
        guard destination != 0 else { throw WSError.midi("No MIDI output is selected.") }
        Self.log(bytes)
        guard bytes.count < 256 else { throw WSError.midi("Message too long for a single packet.") }
        if outPort == 0 { MIDIOutputPortCreate(client, "Output" as CFString, &outPort) }
        var list = MIDIPacketList()
        let packet = MIDIPacketListInit(&list)
        _ = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, packet, 0, bytes.count, bytes)
        let status = MIDISend(outPort, destination, &list)
        if status != noErr { throw WSError.midi("CoreMIDI could not send the message (error \(status)).") }
    }

    /// Sends one complete SysEx message. `completion` is called on the main queue
    /// once CoreMIDI has handed every byte to the driver.
    public func send(_ bytes: [UInt8], completion: ((Bool) -> Void)? = nil) throws {
        guard destination != 0 else { throw WSError.midi("No MIDI output is selected.") }
        Self.log(bytes)

        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes.count)
        buffer.initialize(from: bytes, count: bytes.count)
        let request = UnsafeMutablePointer<MIDISysexSendRequest>.allocate(capacity: 1)
        let context = SendContext(buffer: buffer, request: request, completion: completion)
        let refCon = Unmanaged.passRetained(context)

        request.initialize(to: MIDISysexSendRequest(
            destination: destination,
            data: UnsafePointer(buffer),
            bytesToSend: UInt32(bytes.count),
            complete: false,
            reserved: (0, 0, 0),
            completionProc: { request in
                guard let refCon = request.pointee.completionRefCon else { return }
                let context = Unmanaged<SendContext>.fromOpaque(refCon).takeRetainedValue()
                let finished = request.pointee.bytesToSend == 0
                context.free()
                DispatchQueue.main.async { context.completion?(finished) }
            },
            completionRefCon: refCon.toOpaque()))

        let status = MIDISendSysex(request)
        if status != noErr {
            refCon.release()
            context.free()
            throw WSError.midi("CoreMIDI could not send the message (error \(status)).")
        }
    }
}
