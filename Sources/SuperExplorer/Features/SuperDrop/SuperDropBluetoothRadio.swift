import CoreBluetooth
import Foundation
import SuperExplorerCore

/// NB13 (rule book §20.1, §20.2): the radio behind a seam. **Nothing here is made until the person turned the Bluetooth switch on.** What it hears is
/// 16-byte service UUIDs that start with the magic (§20.2.2) and their strength; what it sends is one such UUID.
enum SuperDropRadioState: String, Sendable {
    case ready, off, unauthorized, unsupported, unknown
}

@MainActor
protocol SuperDropRadio: AnyObject {
    var onHeard: ((_ advertisement: [UInt8], _ rssi: Int) -> Void)? { get set }
    var onState: ((SuperDropRadioState) -> Void)? { get set }
    var state: SuperDropRadioState { get }
    /// `nil` = stop advertising.
    func setAdvertisement(_ bytes: [UInt8]?)
    func setListening(_ on: Bool)
    func stop()
}

// MARK: the real one

/// CoreBluetooth: one `CBPeripheralManager` advertising one 128-bit service UUID, one `CBCentralManager` scanning with no filter. Made only when the switch is on and
/// never under `SE_E2E=1` (a test never touches the owner's Bluetooth). **Hand check:** how a real Mac carries and shows the UUID (overflow area, background) is measured on real Macs.
@MainActor
final class SuperDropCoreBluetoothRadio: NSObject, SuperDropRadio, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralManagerDelegate {
    var onHeard: ((_ advertisement: [UInt8], _ rssi: Int) -> Void)?
    var onState: ((SuperDropRadioState) -> Void)?
    private(set) var state: SuperDropRadioState = .unknown
    private var central: CBCentralManager?
    private var peripheral: CBPeripheralManager?
    private var wanted: [UInt8]?
    private var listening = false

    override init() {
        super.init()
        SuperDropBluetoothCenter.shared.noteObjectMade()
        peripheral = CBPeripheralManager(delegate: self, queue: .main)
        SuperDropBluetoothCenter.shared.noteObjectMade()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private static func map(_ state: CBManagerState) -> SuperDropRadioState {
        switch state {
        case .poweredOn: .ready
        case .poweredOff: .off
        case .unauthorized: .unauthorized
        case .unsupported: .unsupported
        default: .unknown
        }
    }

    private func update(_ new: SuperDropRadioState) {
        guard new != state else { return }
        state = new
        onState?(new)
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
        SuperDropBluetoothCenter.shared.noteAdvertisementStarted()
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
            SuperDropBluetoothCenter.shared.noteScanStarted()
        } else if central.isScanning {
            central.stopScan()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let keys = [CBAdvertisementDataServiceUUIDsKey, CBAdvertisementDataOverflowServiceUUIDsKey]
        for key in keys {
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
        onState = nil
    }
}

// MARK: the stand-in (e2e only)

/// Under `SE_E2E=1`: a radio that touches no Bluetooth. With `SE_SUPERDROP_BLUETOOTH_DIR` the folder is the air: each app writes `adv-<pid>.json` (its advertisement, its place
/// in the room, a heartbeat) and "hears" every other app's file with a strength from the room (`SE_SUPERDROP_BLUETOOTH_AT`, metres): the path-loss model of §20.5 run forwards
/// plus a seeded noise of 2.5 dB, so a test has a sample room. Without the folder it hears nothing.
@MainActor
final class SuperDropFolderRadio: SuperDropRadio {
    var onHeard: ((_ advertisement: [UInt8], _ rssi: Int) -> Void)?
    var onState: ((SuperDropRadioState) -> Void)?
    private(set) var state: SuperDropRadioState
    private let directory: URL?
    private let at: [Double]?
    private var advertisement: [UInt8]?
    private var listening = false
    private var timer: Timer?
    private var step: UInt64 = 0
    private let pid = ProcessInfo.processInfo.processIdentifier

    init(environment: AppEnvironment) {
        directory = environment.superDropBluetoothDir
        at = environment.superDropBluetoothAt
        state = SuperDropRadioState(rawValue: environment.superDropBluetoothState ?? "ready") ?? .ready
        // the stand-in counts the two objects the real radio would make (a central and a peripheral manager), so "no object until turned on" is provable
        SuperDropBluetoothCenter.shared.noteObjectMade()
        SuperDropBluetoothCenter.shared.noteObjectMade()
        if let directory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
    }

    func setAdvertisement(_ bytes: [UInt8]?) {
        advertisement = bytes
        writeFile()
        if bytes != nil { SuperDropBluetoothCenter.shared.noteAdvertisementStarted() }
    }

    func setListening(_ on: Bool) {
        if on, !listening { SuperDropBluetoothCenter.shared.noteScanStarted() }
        listening = on
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let directory { try? FileManager.default.removeItem(at: directory.appendingPathComponent("adv-\(pid).json")) }
        onHeard = nil
        onState = nil
    }

    private var lastWrite = Date.distantPast

    private func writeFile() {
        guard let directory else { return }
        let url = directory.appendingPathComponent("adv-\(pid).json")
        guard let advertisement else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let object: [String: Any] = ["adv": SuperDropSignal.hex(advertisement), "at": at ?? [], "t": Date().timeIntervalSince1970, "pid": Int(pid)]
        if let data = try? JSONSerialization.data(withJSONObject: object) { try? data.write(to: url, options: .atomic) }
        lastWrite = Date()
    }

    private func poll() {
        guard state == .ready else { return }
        if advertisement != nil, Date().timeIntervalSince(lastWrite) > 1 { writeFile() }  // the heartbeat
        guard listening, let directory, let mine = at, mine.count == 2,
            let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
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

    /// A seeded, roughly normal number (the sum of four uniforms, scaled to a standard deviation of 1). Every uniform goes through SplitMix64's finalizer:
    /// a plain multiplicative generator keyed on the step gave numbers that drift slowly from one step to the next, which is not what a radio does.
    private static func noise(listener: Int, speaker: Int, step: UInt64) -> Double {
        func mix(_ value: UInt64) -> UInt64 {
            var z = value &+ 0x9E3779B97F4A7C15
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        let key = mix(UInt64(truncatingIfNeeded: listener) &* 0x100000001B3 ^ mix(UInt64(truncatingIfNeeded: speaker)))
        var sum = 0.0
        for k in 0..<4 {
            sum += Double(mix(key &+ step &* 4 &+ UInt64(k)) >> 11) / Double(1 << 53)
        }
        return (sum - 2) / (4.0 / 12.0).squareRoot()
    }
}
