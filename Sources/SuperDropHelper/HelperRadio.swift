import CoreBluetooth
import Foundation
import SuperExplorerCore

/// NB15 (rule book §22): the helper's radio. **It advertises one token and listens in short bursts: no link, no GATT service, no connection** — until NB16's "Help pass
/// signals on" is on (`setLinks(true)`, §23.11): then, and only then, it carries short links for passed-on messages, and still answers NB14's share channel with nothing.
/// A computer that asks the helper for a Wi-Fi share (NB14) therefore gets no answer at all, as from any Mac that is not advertising. The app's radio (`SuperDropBluetoothRadio`) is
/// in the app target and counts through the app's own center; this one counts for itself, so the two never share state and never exist in one process.
enum HelperRadioState: String {
    case ready, off, unauthorized, unsupported, unknown
}

@MainActor
protocol HelperRadio: AnyObject {
    var onHeard: ((_ advertisement: [UInt8], _ rssi: Int) -> Void)? { get set }
    var state: HelperRadioState { get }
    var isAdvertising: Bool { get }
    var isScanning: Bool { get }
    func setAdvertisement(_ bytes: [UInt8]?)
    func setListening(_ on: Bool)
    /// NB16: another computer opened a link to this one (only while links are on).
    var onIncomingLink: ((any HelperLink) -> Void)? { get set }
    /// NB16: carry short links (the GATT service exists, the stand-in answers requests) or not. Off = exactly NB15's radio.
    func setLinks(_ on: Bool)
    /// NB16: open a link to the computer whose advertisement `matches` (what the radio heard last); `nil` when it cannot be reached or links are off.
    func connect(where matches: @MainActor @escaping ([UInt8]) -> Bool, completion: @escaping @MainActor ((any HelperLink)?) -> Void)
    /// Everything off and every object let go. Synchronous: the helper releases its lock after it returns.
    func stop()
}

/// What the helper's radio did, for the test state and the "nothing runs before both switches" proof.
struct HelperRadioCounters: Equatable {
    var objectsCreated = 0
    var advertisementsStarted = 0
    var scansStarted = 0
    var bursts = 0
}

// MARK: the real one

/// Made only when both switches are on, the app is closed and the Mac is awake; never under `SE_E2E=1`. **Hand check:** a real Developer-ID helper, the question
/// macOS asks for it, and how a real Mac carries the UUID while the helper is a background item.
@MainActor
final class HelperCoreBluetoothRadio: NSObject, HelperRadio, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralManagerDelegate {
    var onHeard: ((_ advertisement: [UInt8], _ rssi: Int) -> Void)?
    var onIncomingLink: ((any HelperLink) -> Void)?
    private(set) var state = HelperRadioState.unknown
    private var central: CBCentralManager?
    private var peripheral: CBPeripheralManager?
    // NB16 (§23.11): what a link needs. Nothing of it exists until `setLinks(true)`.
    private var linksOn = false
    private var linkService: CBMutableService?
    private var linkCharacteristic: CBMutableCharacteristic?
    private var heardPeripherals: [(bytes: [UInt8], peripheral: CBPeripheral, at: Date)] = []
    private var pendingLinks: [UUID: (link: HelperGattCentralLink, completion: @MainActor ((any HelperLink)?) -> Void)] = [:]
    private var activeLinks: [UUID: HelperGattCentralLink] = [:]
    private var incomingLinks: [UUID: HelperGattPeripheralLink] = [:]
    private var wanted: [UInt8]?
    private var listening = false
    private let counters: (HelperRadioCounters) -> Void
    private var tally = HelperRadioCounters()

    init(counters: @escaping (HelperRadioCounters) -> Void) {
        self.counters = counters
        super.init()
        peripheral = CBPeripheralManager(delegate: self, queue: .main)
        central = CBCentralManager(delegate: self, queue: .main)
        tally.objectsCreated = 2
        counters(tally)
    }

    var isAdvertising: Bool { peripheral?.isAdvertising ?? false }
    var isScanning: Bool { central?.isScanning ?? false }

    private static func map(_ state: CBManagerState) -> HelperRadioState {
        switch state {
        case .poweredOn: .ready
        case .poweredOff: .off
        case .unauthorized: .unauthorized
        case .unsupported: .unsupported
        default: .unknown
        }
    }

    private func update(_ new: HelperRadioState) {
        guard new != state else { return }
        state = new
        applyAdvertisement()
        applyListening()
        applyLinkService()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) { update(Self.map(central.state)) }
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) { update(Self.map(peripheral.state)) }

    func setAdvertisement(_ bytes: [UInt8]?) {
        wanted = bytes
        applyAdvertisement()
    }

    private func applyAdvertisement() {
        guard let peripheral, peripheral.state == .poweredOn else { return }
        if peripheral.isAdvertising { peripheral.stopAdvertising() }
        guard let wanted, wanted.count == SuperDropSignal.advertisementBytes else { return }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [CBUUID(data: Data(wanted))]])
        tally.advertisementsStarted += 1
        counters(tally)
    }

    func setListening(_ on: Bool) {
        listening = on
        applyListening()
    }

    private func applyListening() {
        guard let central, central.state == .poweredOn else { return }
        if listening {
            guard !central.isScanning else { return }
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            tally.scansStarted += 1
            counters(tally)
        } else if central.isScanning {
            central.stopScan()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        for key in [CBAdvertisementDataServiceUUIDsKey, CBAdvertisementDataOverflowServiceUUIDsKey] {
            for uuid in (advertisementData[key] as? [CBUUID]) ?? [] {
                let bytes = [UInt8](uuid.data)
                if SuperDropSignal.isSignal(bytes) {
                    onHeard?(bytes, RSSI.intValue)
                    if linksOn {
                        heardPeripherals.removeAll { $0.peripheral.identifier == peripheral.identifier || Date().timeIntervalSince($0.at) > 10 }
                        heardPeripherals.append((bytes, peripheral, Date()))
                        if heardPeripherals.count > 16 { heardPeripherals.removeFirst() }
                    }
                }
            }
        }
    }

    func stop() {
        setLinks(false)
        if let central, central.isScanning { central.stopScan() }
        peripheral?.stopAdvertising()
        central?.delegate = nil
        peripheral?.delegate = nil
        central = nil
        peripheral = nil
        onHeard = nil
        onIncomingLink = nil
    }

    // MARK: NB16 links (GATT; written against the headers, never run here)

    func setLinks(_ on: Bool) {
        guard on != linksOn else { return }
        linksOn = on
        if on {
            applyLinkService()
        } else {
            peripheral?.removeAllServices()
            linkService = nil
            linkCharacteristic = nil
            for link in incomingLinks.values { link.ended() }
            incomingLinks.removeAll()
            for pending in pendingLinks.values {
                central?.cancelPeripheralConnection(pending.link.peripheral)
                pending.completion(nil)
            }
            pendingLinks.removeAll()
            for link in activeLinks.values { link.close() }
            activeLinks.removeAll()
            heardPeripherals.removeAll()
        }
    }

    private func applyLinkService() {
        guard linksOn, linkService == nil, let peripheral, peripheral.state == .poweredOn else { return }
        // no encryption property or permission on either characteristic: a connection needs no system pairing, and nothing on it is readable
        let write = CBMutableCharacteristic(type: HelperGatt.write, properties: [.write], value: nil, permissions: [.writeable])
        let notify = CBMutableCharacteristic(type: HelperGatt.notify, properties: [.notify], value: nil, permissions: [])
        let service = CBMutableService(type: HelperGatt.service, primary: true)
        service.characteristics = [write, notify]
        linkService = service
        linkCharacteristic = notify
        peripheral.add(service)
    }

    func connect(where matches: @MainActor @escaping ([UInt8]) -> Bool, completion: @escaping @MainActor ((any HelperLink)?) -> Void) {
        guard linksOn, state == .ready, let central else { completion(nil); return }
        let now = Date()
        guard let found = heardPeripherals.last(where: { now.timeIntervalSince($0.at) < 10 && matches($0.bytes) }) else { completion(nil); return }
        let link = HelperGattCentralLink(peripheral: found.peripheral) { [weak self] peripheral in self?.central?.cancelPeripheralConnection(peripheral) }
        pendingLinks[found.peripheral.identifier] = (link, completion)
        central.connect(found.peripheral)
        Task { @MainActor [weak self] in  // a connection that does not come up in 10 s is none
            try? await Task.sleep(for: .seconds(10))
            guard let self, let pending = pendingLinks.removeValue(forKey: found.peripheral.identifier) else { return }
            self.central?.cancelPeripheralConnection(found.peripheral)
            pending.completion(nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let pending = pendingLinks[peripheral.identifier] else { return }
        pending.link.open { [weak self] ok in
            guard let self, let entry = pendingLinks.removeValue(forKey: peripheral.identifier) else { return }
            if ok { activeLinks[peripheral.identifier] = entry.link }
            entry.completion(ok ? entry.link : nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        pendingLinks.removeValue(forKey: peripheral.identifier)?.completion(nil)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        pendingLinks.removeValue(forKey: peripheral.identifier)?.completion(nil)
        activeLinks.removeValue(forKey: peripheral.identifier)?.connectionLost()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard linksOn, let linkCharacteristic else { return }
        let link = HelperGattPeripheralLink(central: central, manager: peripheral, characteristic: linkCharacteristic)
        incomingLinks[central.identifier] = link
        onIncomingLink?(link)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        incomingLinks.removeValue(forKey: central.identifier)?.ended()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            if linksOn, let value = request.value { incomingLinks[request.central.identifier]?.received(value) }
            peripheral.respond(to: request, withResult: .success)
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) { for link in incomingLinks.values { link.flush() } }
}

// MARK: the stand-in (e2e only)

/// Under `SE_E2E=1` with `SE_SUPERDROP_BLUETOOTH_DIR`: the same air as NB13's stand-in (`adv-<pid>.json`, a heartbeat, a place in the room, the path-loss model run
/// forwards with a seeded noise), so the app and the helper hear each other in a test. **Without `setLinks(true)` it never answers a link request** (NB15: the request is removed and nothing else
/// happens); with it (NB16) it answers like the app's stand-in, inside the stand-in's range.
@MainActor
final class HelperFolderRadio: HelperRadio {
    var onHeard: ((_ advertisement: [UInt8], _ rssi: Int) -> Void)?
    var onIncomingLink: ((any HelperLink) -> Void)?
    private(set) var state: HelperRadioState
    let directory: URL?
    let at: [Double]?
    /// NB16: who hears whom (`SE_SUPERDROP_BLUETOOTH_RANGE`), the same rule as the app's stand-in.
    let range: Double?
    private(set) var linksOn = false
    private var advertisement: [UInt8]?
    private var listening = false
    private var timer: Timer?
    private var step: UInt64 = 0
    private var lastWrite = Date.distantPast
    let pid = ProcessInfo.processInfo.processIdentifier
    private let counters: (HelperRadioCounters) -> Void
    private var tally = HelperRadioCounters()

    init(environment: AppEnvironment, counters: @escaping (HelperRadioCounters) -> Void) {
        directory = environment.superDropBluetoothDir
        at = environment.superDropBluetoothAt
        range = environment.superDropBluetoothRange
        state = HelperRadioState(rawValue: environment.superDropBluetoothState ?? "ready") ?? .ready
        self.counters = counters
        tally.objectsCreated = 2  // what the real one makes: a central and a peripheral manager
        counters(tally)
        if let directory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
    }

    var isAdvertising: Bool { advertisement != nil && state == .ready }
    var isScanning: Bool { listening && state == .ready }

    func setLinks(_ on: Bool) { linksOn = on }

    func connect(where matches: @MainActor @escaping ([UInt8]) -> Bool, completion: @escaping @MainActor ((any HelperLink)?) -> Void) {
        connectLink(where: matches, completion: completion)
    }

    func setAdvertisement(_ bytes: [UInt8]?) {
        let changed = bytes != advertisement
        advertisement = bytes
        writeFile()
        if bytes != nil, changed, state == .ready {
            tally.advertisementsStarted += 1
            counters(tally)
        }
    }

    func setListening(_ on: Bool) {
        if on, !listening, state == .ready {
            tally.scansStarted += 1
            counters(tally)
        }
        listening = on
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let directory { SuperDropStandInAir.remove(directory: directory, pid: pid) }
        advertisement = nil
        listening = false
        linksOn = false
        onHeard = nil
        onIncomingLink = nil
    }

    private func writeFile() {
        guard let directory else { return }
        guard let advertisement, state == .ready else {
            SuperDropStandInAir.remove(directory: directory, pid: pid)
            return
        }
        SuperDropStandInAir.write(advertisement: advertisement, at: at, directory: directory, pid: pid)
        lastWrite = Date()
    }

    private func poll() {
        guard state == .ready, let directory else { return }
        if advertisement != nil, Date().timeIntervalSince(lastWrite) > 1 { writeFile() }  // the heartbeat
        if linksOn {
            acceptLinks(in: directory)
        } else if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            // no link: a request for this process is dropped, so the asking side sees nothing come up
            for file in files where file.lastPathComponent.hasPrefix("connect-\(pid)-") { try? FileManager.default.removeItem(at: file) }
        }
        guard listening, let mine = at, mine.count == 2 else { return }
        step &+= 1
        // the format of the air is Core's, shared with the app's stand-in (`SuperDropStandInAir`)
        for hit in SuperDropStandInAir.heard(directory: directory, listener: pid, at: mine, step: step, range: range) { onHeard?(hit.bytes, hit.rssi) }
    }
}
