import CoreBluetooth
import Foundation
import SuperExplorerCore

/// NB15 (rule book §22): the helper's radio. **It only advertises one token and listens in short bursts: no link, no GATT service, no connection.** A computer that
/// asks the helper for a Wi-Fi share (NB14) therefore gets no answer at all, as from any Mac that is not advertising. The app's radio (`SuperDropBluetoothRadio`) is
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
    private(set) var state = HelperRadioState.unknown
    private var central: CBCentralManager?
    private var peripheral: CBPeripheralManager?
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
                if SuperDropSignal.isSignal(bytes) { onHeard?(bytes, RSSI.intValue) }
            }
        }
    }

    func stop() {
        if let central, central.isScanning { central.stopScan() }
        peripheral?.stopAdvertising()
        central?.delegate = nil
        peripheral?.delegate = nil
        central = nil
        peripheral = nil
        onHeard = nil
    }
}

// MARK: the stand-in (e2e only)

/// Under `SE_E2E=1` with `SE_SUPERDROP_BLUETOOTH_DIR`: the same air as NB13's stand-in (`adv-<pid>.json`, a heartbeat, a place in the room, the path-loss model run
/// forwards with a seeded noise), so the app and the helper hear each other in a test. It never answers a link request: the request is removed and nothing else happens.
@MainActor
final class HelperFolderRadio: HelperRadio {
    var onHeard: ((_ advertisement: [UInt8], _ rssi: Int) -> Void)?
    private(set) var state: HelperRadioState
    private let directory: URL?
    private let at: [Double]?
    private var advertisement: [UInt8]?
    private var listening = false
    private var timer: Timer?
    private var step: UInt64 = 0
    private var lastWrite = Date.distantPast
    private let pid = ProcessInfo.processInfo.processIdentifier
    private let counters: (HelperRadioCounters) -> Void
    private var tally = HelperRadioCounters()

    init(environment: AppEnvironment, counters: @escaping (HelperRadioCounters) -> Void) {
        directory = environment.superDropBluetoothDir
        at = environment.superDropBluetoothAt
        state = HelperRadioState(rawValue: environment.superDropBluetoothState ?? "ready") ?? .ready
        self.counters = counters
        tally.objectsCreated = 2  // what the real one makes: a central and a peripheral manager
        counters(tally)
        if let directory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
    }

    var isAdvertising: Bool { advertisement != nil && state == .ready }
    var isScanning: Bool { listening && state == .ready }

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
        if let directory { try? FileManager.default.removeItem(at: directory.appendingPathComponent("adv-\(pid).json")) }
        advertisement = nil
        listening = false
        onHeard = nil
    }

    private func writeFile() {
        guard let directory else { return }
        let url = directory.appendingPathComponent("adv-\(pid).json")
        guard let advertisement, state == .ready else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let object: [String: Any] = ["adv": SuperDropSignal.hex(advertisement), "at": at ?? [], "t": Date().timeIntervalSince1970, "pid": Int(pid)]
        if let data = try? JSONSerialization.data(withJSONObject: object) { try? data.write(to: url, options: .atomic) }
        lastWrite = Date()
    }

    private func poll() {
        guard state == .ready, let directory else { return }
        if advertisement != nil, Date().timeIntervalSince(lastWrite) > 1 { writeFile() }  // the heartbeat
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        // no link: a request for this process is dropped, so the asking side sees nothing come up
        for file in files where file.lastPathComponent.hasPrefix("connect-\(pid)-") { try? FileManager.default.removeItem(at: file) }
        guard listening, let mine = at, mine.count == 2 else { return }
        step &+= 1
        let now = Date().timeIntervalSince1970
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.lastPathComponent.hasPrefix("adv-") {
            guard file.lastPathComponent != "adv-\(pid).json", let data = try? Data(contentsOf: file),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let text = object["adv"] as? String, let bytes = SuperDropSignal.bytes(hex: text), SuperDropSignal.isSignal(bytes),
                let there = object["at"] as? [Double], there.count == 2, let beat = object["t"] as? Double, now - beat < 4,
                let speaker = object["pid"] as? Int
            else { continue }
            let d = max(0.1, hypot(mine[0] - there[0], mine[1] - there[1]))
            let rssi = SuperDropRanging.p1m - 10 * SuperDropRanging.exponent * log10(d) + Self.noise(listener: Int(pid), speaker: speaker, step: step) * 2.5
            onHeard?(bytes, Int(rssi.rounded()))
        }
    }

    /// The same seeded, roughly normal noise as the app's stand-in.
    private static func noise(listener: Int, speaker: Int, step: UInt64) -> Double {
        func mix(_ value: UInt64) -> UInt64 {
            var z = value &+ 0x9E3779B97F4A7C15
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        let key = mix(UInt64(truncatingIfNeeded: listener) &* 0x100000001B3 ^ mix(UInt64(truncatingIfNeeded: speaker)))
        var sum = 0.0
        for k in 0..<4 { sum += Double(mix(key &+ step &* 4 &+ UInt64(k)) >> 11) / Double(1 << 53) }
        return (sum - 2) / (4.0 / 12.0).squareRoot()
    }
}
