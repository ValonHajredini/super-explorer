import CoreBluetooth
import Foundation
import SuperExplorerCore

// NB16 (rule book §23.5, §23.11): the helper's half of the short Bluetooth links that carry a passed-on message. **Bytes only**: what travels is a passed-on envelope the helper
// never opens or a "who is near" message of tokens; NB14's share channel is not answered here (a link whose first frame is NB14's is closed). A link exists only while the helper
// passes signals on (`setLinks(true)`): with that off the helper's radio has no service and answers no request, exactly as NB15 left it.

@MainActor
protocol HelperLink: AnyObject {
    var onData: ((_ bytes: [UInt8]) -> Void)? { get set }
    var onClosed: (() -> Void)? { get set }
    func send(_ data: Data)
    func close()
}

// MARK: the stand-in (e2e only): the same four files in the air as the app's stand-in, so an app and a helper can talk

@MainActor
final class HelperFolderLink: HelperLink {
    var onData: ((_ bytes: [UInt8]) -> Void)?
    var onClosed: (() -> Void)?
    private let directory: URL
    private let id: String
    private let sendURL: URL
    private let receiveURL: URL
    private let myMarker: URL
    private let theirMarker: URL
    private var offset: UInt64 = 0
    private var timer: Timer?
    private var closed = false

    init(directory: URL, id: String, initiating: Bool) {
        self.directory = directory
        self.id = id
        let i2r = directory.appendingPathComponent("link-\(id).i2r"), r2i = directory.appendingPathComponent("link-\(id).r2i")
        sendURL = initiating ? i2r : r2i
        receiveURL = initiating ? r2i : i2r
        myMarker = directory.appendingPathComponent("link-\(id).closed-\(initiating ? "i" : "r")")
        theirMarker = directory.appendingPathComponent("link-\(id).closed-\(initiating ? "r" : "i")")
        for url in [i2r, r2i] where !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: Data()) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
    }

    func send(_ data: Data) {
        guard !closed, let handle = try? FileHandle(forWritingTo: sendURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    private func poll() {
        guard !closed else { return }
        if let handle = try? FileHandle(forReadingFrom: receiveURL) {
            defer { try? handle.close() }
            try? handle.seek(toOffset: offset)
            if let data = try? handle.readToEnd(), !data.isEmpty {
                offset += UInt64(data.count)
                onData?([UInt8](data))
            }
        }
        if !closed, FileManager.default.fileExists(atPath: theirMarker.path) { finish(notifyOther: false) }
    }

    func close() { finish(notifyOther: true) }

    private func finish(notifyOther: Bool) {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        timer = nil
        if notifyOther { FileManager.default.createFile(atPath: myMarker.path, contents: Data()) }
        else { for ext in ["i2r", "r2i", "up", "closed-i", "closed-r"] { try? FileManager.default.removeItem(at: directory.appendingPathComponent("link-\(id).\(ext)")) } }
        let callback = onClosed
        onClosed = nil
        onData = nil
        callback?()
    }
}

extension HelperFolderRadio {
    func connectLink(where matches: @MainActor @escaping ([UInt8]) -> Bool, completion: @escaping @MainActor ((any HelperLink)?) -> Void) {
        guard linksOn, state == .ready, let directory else { completion(nil); return }
        var target: Int?
        for air in SuperDropStandInAir.live(directory: directory) where air.speaker != Int(pid) && SuperDropStandInAir.inRange(at, air.at, range: range) && matches(air.bytes) { target = air.speaker }
        guard let target else { completion(nil); return }
        let id = UUID().uuidString.lowercased().prefix(12).description
        let link = HelperFolderLink(directory: directory, id: id, initiating: true)
        let request: [String: Any] = ["from": Int(pid), "at": at ?? []]
        guard let data = try? JSONSerialization.data(withJSONObject: request),
            (try? data.write(to: directory.appendingPathComponent("connect-\(target)-\(id).json"), options: .atomic)) != nil
        else {
            link.close()
            completion(nil)
            return
        }
        let up = directory.appendingPathComponent("link-\(id).up")
        Task { @MainActor in
            for _ in 0..<50 {
                if FileManager.default.fileExists(atPath: up.path) { completion(link); return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            link.close()
            completion(nil)
        }
    }

    func acceptLinks(in directory: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        let prefix = "connect-\(pid)-"
        for file in files where file.lastPathComponent.hasPrefix(prefix) && file.pathExtension == "json" {
            let id = String(file.deletingPathExtension().lastPathComponent.dropFirst(prefix.count))
            let requester = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            try? FileManager.default.removeItem(at: file)
            guard linksOn, isAdvertising else { continue }  // a Mac that is not showing itself, or that does not pass on, answers no link
            guard SuperDropStandInAir.inRange(requester?["at"] as? [Double], at, range: range) else { continue }
            guard !id.isEmpty, id.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { continue }
            let link = HelperFolderLink(directory: directory, id: id, initiating: false)
            FileManager.default.createFile(atPath: directory.appendingPathComponent("link-\(id).up").path, contents: Data())
            onIncomingLink?(link)
        }
    }
}

// MARK: the real one (GATT), written against the SDK's headers only and never run in development (hand check, two spare Macs)

enum HelperGatt {
    // The same fixed service and characteristics as the app's (rule book §21.1): a passer-by may connect and learns nothing, because nothing on it is readable.
    static let service = CBUUID(string: "5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D14")
    static let write = CBUUID(string: "5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D15")
    static let notify = CBUUID(string: "5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D16")
    static let floorPiece = 20
}

/// The initiator's end: a connected peripheral whose notify characteristic is subscribed; writes with response, one at a time.
@MainActor
final class HelperGattCentralLink: NSObject, HelperLink, @preconcurrency CBPeripheralDelegate {
    var onData: ((_ bytes: [UInt8]) -> Void)?
    var onClosed: (() -> Void)?
    let peripheral: CBPeripheral
    private let cancel: @MainActor (CBPeripheral) -> Void
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var queue: [Data] = []
    private var writing = false
    private var closed = false
    private var opened: (@MainActor (Bool) -> Void)?

    init(peripheral: CBPeripheral, cancel: @escaping @MainActor (CBPeripheral) -> Void) {
        self.peripheral = peripheral
        self.cancel = cancel
        super.init()
        peripheral.delegate = self
    }

    func open(_ completion: @escaping @MainActor (Bool) -> Void) {
        opened = completion
        peripheral.discoverServices([HelperGatt.service])
    }

    func connectionLost() {
        guard !closed else { return }
        closed = true
        opened?(false)
        opened = nil
        onClosed?()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == HelperGatt.service }) else { return fail() }
        peripheral.discoverCharacteristics([HelperGatt.write, HelperGatt.notify], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let write = service.characteristics?.first(where: { $0.uuid == HelperGatt.write }),
            let notify = service.characteristics?.first(where: { $0.uuid == HelperGatt.notify })
        else { return fail() }
        writeCharacteristic = write
        notifyCharacteristic = notify
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.isNotifying else { return fail() }
        opened?(true)
        opened = nil
        pump()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        onData?([UInt8](value))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        writing = false
        if error != nil { return close() }
        pump()
    }

    private func fail() {
        opened?(false)
        opened = nil
        close()
    }

    func send(_ data: Data) {
        guard !closed else { return }
        let piece = max(HelperGatt.floorPiece, peripheral.maximumWriteValueLength(for: .withResponse))
        var start = data.startIndex
        while start < data.endIndex {
            let end = data.index(start, offsetBy: piece, limitedBy: data.endIndex) ?? data.endIndex
            queue.append(data[start..<end])
            start = end
        }
        pump()
    }

    private func pump() {
        guard !writing, !closed, let writeCharacteristic, !queue.isEmpty else { return }
        writing = true
        peripheral.writeValue(queue.removeFirst(), for: writeCharacteristic, type: .withResponse)
    }

    func close() {
        guard !closed else { return }
        closed = true
        queue.removeAll()
        if let notifyCharacteristic, peripheral.state == .connected { peripheral.setNotifyValue(false, for: notifyCharacteristic) }
        onClosed?()
        cancel(peripheral)
    }
}

/// The answerer's end: one subscribed central.
@MainActor
final class HelperGattPeripheralLink: HelperLink {
    var onData: ((_ bytes: [UInt8]) -> Void)?
    var onClosed: (() -> Void)?
    private let central: CBCentral
    private let manager: CBPeripheralManager
    private let characteristic: CBMutableCharacteristic
    private var queue: [Data] = []
    private var closed = false

    init(central: CBCentral, manager: CBPeripheralManager, characteristic: CBMutableCharacteristic) {
        self.central = central
        self.manager = manager
        self.characteristic = characteristic
    }

    func received(_ value: Data) {
        guard !closed else { return }
        onData?([UInt8](value))
    }

    func send(_ data: Data) {
        guard !closed else { return }
        let piece = max(HelperGatt.floorPiece, central.maximumUpdateValueLength)
        var start = data.startIndex
        while start < data.endIndex {
            let end = data.index(start, offsetBy: piece, limitedBy: data.endIndex) ?? data.endIndex
            queue.append(data[start..<end])
            start = end
        }
        flush()
    }

    func flush() {
        while !closed, let next = queue.first {
            guard manager.updateValue(next, for: characteristic, onSubscribedCentrals: [central]) else { return }
            queue.removeFirst()
        }
    }

    func ended() {
        guard !closed else { return }
        closed = true
        queue.removeAll()
        onClosed?()
    }

    func close() { ended() }
}
