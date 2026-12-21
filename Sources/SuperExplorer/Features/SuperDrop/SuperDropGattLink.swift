import CoreBluetooth
import Foundation

/// NB14 (rule book §21.1): the real link. One fixed GATT service with TWO characteristics — one to write (initiator → answerer, with response) and one to be notified on
/// (answerer → initiator): the initiator (a central) subscribes and writes, the answerer (the peripheral) receives the writes and notifies. Both are **unencrypted and need
/// no system pairing** (no `...EncryptionRequired` property or permission): the encryption is the channel's own, so a passer-by may connect and learns nothing. **It carries bytes only**: every byte is sealed by `SuperDropShareChannel` before it gets here, and the
/// frame reader reassembles by length, so it does not matter how many pieces the radio cuts a frame into. **Never run on the developer's Mac: a hand check on two spare Macs**
/// (it needs the Bluetooth question, which no test and no development run may raise). Written against the SDK's headers only.
enum SuperDropGatt {
    static let service = CBUUID(string: "5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D14")
    /// Written by the initiator.
    static let writeCharacteristic = CBUUID(string: "5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D15")
    /// Notified by the answerer.
    static let notifyCharacteristic = CBUUID(string: "5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D16")
    /// What a piece may be when the radio says nothing more (the lowest ATT payload: 23 - 3).
    static let floorPiece = 20
}

/// The initiator's end: a connected `CBPeripheral` whose characteristic is subscribed.
@MainActor
final class SuperDropGattCentralLink: NSObject, SuperDropRadioLink, @preconcurrency CBPeripheralDelegate {
    var onData: ((_ bytes: [UInt8]) -> Void)?
    var onClosed: (() -> Void)?
    private let peripheral: CBPeripheral
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var queue: [Data] = []
    private var writing = false
    private var closed = false
    private var opened: (@MainActor (Bool) -> Void)?

    init(peripheral: CBPeripheral) {
        self.peripheral = peripheral
        super.init()
        peripheral.delegate = self
    }

    /// Called once the connection is up: find the service, the characteristic, and subscribe.
    func open(_ completion: @escaping @MainActor (Bool) -> Void) {
        opened = completion
        peripheral.discoverServices([SuperDropGatt.service])
    }

    func connectionLost() {
        guard !closed else { return }
        closed = true
        opened?(false)
        opened = nil
        onClosed?()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == SuperDropGatt.service }) else { return fail() }
        peripheral.discoverCharacteristics([SuperDropGatt.writeCharacteristic, SuperDropGatt.notifyCharacteristic], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil,
              let write = service.characteristics?.first(where: { $0.uuid == SuperDropGatt.writeCharacteristic }),
              let notify = service.characteristics?.first(where: { $0.uuid == SuperDropGatt.notifyCharacteristic }) else { return fail() }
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
        let piece = max(SuperDropGatt.floorPiece, peripheral.maximumWriteValueLength(for: .withResponse))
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
        SuperDropGattCentralLink.cancel?(peripheral)
    }

    /// Set by the radio: cancels the connection.
    nonisolated(unsafe) static var cancel: (@MainActor (CBPeripheral) -> Void)?  // set once by the radio on the main actor, only ever read there
}

/// The answerer's end: one subscribed central.
@MainActor
final class SuperDropGattPeripheralLink: SuperDropRadioLink {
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

    /// A write after the link ended (a refused or cut-off central that stays connected) is dropped on the floor.
    func received(_ value: Data) {
        guard !closed else { return }
        onData?([UInt8](value))
    }

    func send(_ data: Data) {
        guard !closed else { return }
        let piece = max(SuperDropGatt.floorPiece, central.maximumUpdateValueLength)
        var start = data.startIndex
        while start < data.endIndex {
            let end = data.index(start, offsetBy: piece, limitedBy: data.endIndex) ?? data.endIndex
            queue.append(data[start..<end])
            start = end
        }
        flush()
    }

    /// Also called when the radio says it can take more (`peripheralManagerIsReady(toUpdateSubscribers:)`).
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

    var centralID: UUID { central.identifier }
}

// MARK: the real radio's half of the link

extension SuperDropCoreBluetoothRadio {
    /// The answerer's service: added once, with the first advertisement (it shows nothing until somebody connects).
    func addLinkServiceIfNeeded(to manager: CBPeripheralManager) {
        guard !serviceAddedForLinks else { return }
        serviceAddedForLinks = true
        // no encryption property or permission on either: a connection needs no system pairing (the channel seals everything itself, §21.1)
        let write = CBMutableCharacteristic(type: SuperDropGatt.writeCharacteristic, properties: [.write], value: nil, permissions: [.writeable])
        let notify = CBMutableCharacteristic(type: SuperDropGatt.notifyCharacteristic, properties: [.notify], value: nil, permissions: [])
        let service = CBMutableService(type: SuperDropGatt.service, primary: true)
        service.characteristics = [write, notify]
        linkCharacteristicStore = notify
        manager.add(service)
    }

    /// The service goes with the advertisement: nothing can connect to a Mac that is not showing itself, and a link that was up ends.
    func removeLinkService(from manager: CBPeripheralManager) {
        guard serviceAddedForLinks else { return }
        serviceAddedForLinks = false
        manager.removeAllServices()
        linkCharacteristicStore = nil
        let links = incomingStore
        incomingStore.removeAll()
        for link in links.values { link.ended() }
    }

    func connect(where matches: @MainActor @escaping ([UInt8]) -> Bool, completion: @escaping @MainActor ((any SuperDropRadioLink)?) -> Void) {
        guard state == .ready, let central else { completion(nil); return }
        let now = Date()
        guard let found = heardPeripheralsStore.last(where: { now.timeIntervalSince($0.at) < 10 && matches($0.bytes) }) else { completion(nil); return }
        let link = SuperDropGattCentralLink(peripheral: found.peripheral)
        outgoingStore[found.peripheral.identifier] = (link, completion)
        central.connect(found.peripheral)
        // a connection that does not come up in 10 s is none
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, let pending = outgoingStore.removeValue(forKey: found.peripheral.identifier) else { return }
            central.cancelPeripheralConnection(found.peripheral)
            pending.completion(nil)
        }
    }

    func linkConnected(_ peripheral: CBPeripheral) {
        guard let pending = outgoingStore[peripheral.identifier] else { return }
        pending.link.open { [weak self] ok in
            guard let self, let entry = outgoingStore.removeValue(forKey: peripheral.identifier) else { return }
            if ok { activeCentralLinks[peripheral.identifier] = entry.link }
            entry.completion(ok ? entry.link : nil)
        }
    }

    func linkFailed(_ peripheral: CBPeripheral) {
        if let pending = outgoingStore.removeValue(forKey: peripheral.identifier) { pending.completion(nil) }
        // a link that was up
        activeCentralLinks[peripheral.identifier]?.connectionLost()
    }

    func subscribed(_ central: CBCentral, to manager: CBPeripheralManager) {
        guard let characteristic = linkCharacteristicStore else { return }
        let link = SuperDropGattPeripheralLink(central: central, manager: manager, characteristic: characteristic)
        incomingStore[central.identifier] = link
        onIncomingLink?(link)
    }

    func unsubscribed(_ central: CBCentral) {
        incomingStore.removeValue(forKey: central.identifier)?.ended()
    }

    func written(_ requests: [CBATTRequest], to manager: CBPeripheralManager) {
        for request in requests {
            if let value = request.value { incomingStore[request.central.identifier]?.received(value) }
            manager.respond(to: request, withResult: .success)
        }
    }

    func readyToNotify() { for link in incomingStore.values { link.flush() } }
}

// MARK: the delegate calls the link needs (the class already adopts both delegates)

extension SuperDropCoreBluetoothRadio {
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) { linkConnected(peripheral) }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { linkFailed(peripheral) }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        linkFailed(peripheral)
        activeCentralLinks.removeValue(forKey: peripheral.identifier)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) { subscribed(central, to: peripheral) }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) { unsubscribed(central) }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) { written(requests, to: peripheral) }
    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) { readyToNotify() }
}
