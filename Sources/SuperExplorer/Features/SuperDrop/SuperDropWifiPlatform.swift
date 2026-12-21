import AppKit
import CoreLocation
import CoreWLAN
import Foundation
import Observation
import SuperExplorerCore

// NB14 (rule book §21.8–§21.9): what the program asks of the Mac about Wi-Fi — the name and kind of the network it is on, the Location question that
// gates the name, and joining a network. One seam: the real one (CoreWLAN + CoreLocation) is never run in development or in a test; the stand-in
// reads a folder (`SE_SUPERDROP_WIFI_DIR`, e2e only) and "joins" by moving the app to another network folder.

enum SuperDropLocationState: String {
    case notDetermined, allowed, denied
}

/// The network this Mac is on, as far as the macOS answers. `ssid` is `nil` without Location access (macOS gives the name only to an app that may know where it is).
struct SuperDropCurrentWifi {
    var ssid: String?
    /// `CWSecurity.rawValue`, or `nil` when there is no Wi-Fi network.
    var security: Int?
}

@MainActor
protocol SuperDropWifiPlatform: AnyObject {
    var name: String { get }
    var locationState: SuperDropLocationState { get }
    /// Raises the Location question when it was never answered. Called only when the person pressed Continue.
    func requestLocation() async -> SuperDropLocationState
    func current() -> SuperDropCurrentWifi?
    /// Join `ssid`. `nil` = joined. Called only after the person pressed Join.
    func join(ssid: String, security: SuperDropWifiSecurity, password: SuperDropWifiSecret) async -> SuperDropWifiJoinFailure?
}

enum SuperDropWifiPlatforms {
    @MainActor static func make(environment: AppEnvironment) -> any SuperDropWifiPlatform {
        if environment.isE2E { return SuperDropFolderWifi(environment: environment) }
        return SuperDropCoreWifi()
    }
}

// MARK: the real one (CoreWLAN, CoreLocation) — never run here

/// `CWWiFiClient` / `CWInterface` and `CLLocationManager`, measured from the macOS SDK headers (rule book §21.8): `ssid()` is nil without Location authorisation;
/// `scanForNetworks(withName:)` and `associateToNetwork(_:password:)` block, so they run off the main thread; the password is read from the secret at the last moment
/// into a `String` that lives for the call.
@MainActor
final class SuperDropCoreWifi: NSObject, SuperDropWifiPlatform, @preconcurrency CLLocationManagerDelegate {
    let name = "corewlan"
    private var manager: CLLocationManager?
    private var waiting: CheckedContinuation<SuperDropLocationState, Never>?

    var locationState: SuperDropLocationState {
        switch (manager ?? CLLocationManager()).authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: .allowed
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func requestLocation() async -> SuperDropLocationState {
        let state = locationState
        guard state == .notDetermined else { return state }
        let manager = CLLocationManager()
        manager.delegate = self
        self.manager = manager
        return await withCheckedContinuation { continuation in
            waiting = continuation
            manager.requestWhenInUseAuthorization()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined, let waiting else { return }
        self.waiting = nil
        waiting.resume(returning: locationState)
    }

    func current() -> SuperDropCurrentWifi? {
        guard let interface = CWWiFiClient.shared().interface(), interface.powerOn() else { return nil }
        let security = interface.security()
        let ssid = locationState == .allowed ? interface.ssid() : nil
        guard ssid != nil || security != .none || interface.serviceActive() else { return nil }
        return SuperDropCurrentWifi(ssid: ssid, security: security.rawValue)
    }

    func join(ssid: String, security: SuperDropWifiSecurity, password: SuperDropWifiSecret) async -> SuperDropWifiJoinFailure? {
        let text: String? = security == .open ? nil : password.withText { $0 }
        return await Task.detached(priority: .userInitiated) { Self.perform(ssid: ssid, password: text) }.value
    }

    /// Blocking. Error codes are `CWErr` (`CoreWLANTypes.h`): -3909 association denied, -3912 challenge failure, -3925 supplicant timeout (the four-way handshake
    /// did not complete: a wrong password), -3905 timeout, -3930 operation not permitted.
    nonisolated private static func perform(ssid: String, password: String?) -> SuperDropWifiJoinFailure? {
        guard let interface = CWWiFiClient.shared().interface(), interface.powerOn() else { return .failed }
        let found: Set<CWNetwork>
        do { found = try interface.scanForNetworks(withName: ssid) } catch { return failure(of: error, scanning: true) }
        guard let network = found.first else { return .notFound }
        do {
            try interface.associate(to: network, password: password)
            return nil
        } catch {
            return failure(of: error, scanning: false)
        }
    }

    nonisolated private static func failure(of error: Error, scanning: Bool) -> SuperDropWifiJoinFailure {
        let ns = error as NSError
        guard ns.domain == CWErrorDomain else { return .failed }
        switch ns.code {
        case -3909, -3912, -3925: return .wrongPassword
        case -3930: return .refused
        case -3905: return scanning ? .notFound : .outOfRange
        default: return .failed
        }
    }
}

// MARK: the stand-in (e2e only)

/// `SE_SUPERDROP_WIFI_DIR/networks/<ssid>.json` = `{ssid, security (a CWSecurity raw value), password, netDir (the Super Drop network folder it is), networkID}`.
/// This app's own state is `<SE_USER_DATA>/superdrop/e2e-wifi.json` = `{ssid, security, location: allowed|denied|notDetermined, locationAnswer: allowed|denied}`.
/// A join looks the name up, checks the password and moves the app to that network: the directory transport's folder and the network id of NB9.
@MainActor
final class SuperDropFolderWifi: SuperDropWifiPlatform {
    let name = "stand-in"
    private let environment: AppEnvironment
    /// What the stand-in did, for the test state: `joinRequests` (the platform was asked to join), `joined`, `failed`. Never a password.
    private(set) var joinRequests = 0
    private(set) var joined: [String] = []
    private(set) var failures: [String] = []
    private(set) var locationAsks = 0

    init(environment: AppEnvironment) { self.environment = environment }

    private var stateFile: URL { environment.userData.appendingPathComponent("superdrop/e2e-wifi.json") }

    private func read() -> [String: Any] {
        guard let data = try? Data(contentsOf: stateFile), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return json
    }

    private func write(_ json: [String: Any]) {
        try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: json) { try? data.write(to: stateFile, options: .atomic) }
    }

    var locationState: SuperDropLocationState { SuperDropLocationState(rawValue: read()["location"] as? String ?? "allowed") ?? .allowed }

    func requestLocation() async -> SuperDropLocationState {
        locationAsks += 1
        var json = read()
        if locationState == .notDetermined {
            json["location"] = json["locationAnswer"] as? String ?? "allowed"
            write(json)
        }
        return locationState
    }

    func current() -> SuperDropCurrentWifi? {
        let json = read()
        guard let ssid = json["ssid"] as? String else { return nil }
        let security = (json["security"] as? NSNumber)?.intValue ?? network(named: ssid)?.security ?? 4
        return SuperDropCurrentWifi(ssid: locationState == .allowed ? ssid : nil, security: security)
    }

    private struct Network {
        var ssid: String
        var security: Int
        var password: String
        var netDir: String?
        var networkID: String?
    }

    private func network(named ssid: String) -> Network? {
        guard let dir = environment.superDropWifiDir else { return nil }
        let file = dir.appendingPathComponent("networks").appendingPathComponent(ssid + ".json")
        guard let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Network(
            ssid: json["ssid"] as? String ?? ssid, security: (json["security"] as? NSNumber)?.intValue ?? 4, password: json["password"] as? String ?? "",
            netDir: json["netDir"] as? String, networkID: json["networkID"] as? String)
    }

    func join(ssid: String, security: SuperDropWifiSecurity, password: SuperDropWifiSecret) async -> SuperDropWifiJoinFailure? {
        joinRequests += 1
        try? await Task.sleep(for: .milliseconds(300))
        // `scanNeedsLocation` in the state file stands for a macOS that does not let an app without Location look for a network by name (a hand check on the real one)
        if read()["scanNeedsLocation"] as? Bool == true, locationState != .allowed {
            failures.append("notFound")
            return .notFound
        }
        guard let target = network(named: ssid) else {
            failures.append("notFound")
            return .notFound
        }
        if SuperDropWifiKind.classify(cwSecurity: target.security) == .personal {
            let given: String = password.withText { $0 }
            guard given == target.password else {
                failures.append("wrongPassword")
                return .wrongPassword
            }
        }
        var json = read()
        json["ssid"] = target.ssid
        json["security"] = target.security
        write(json)
        if let id = target.networkID {
            try? id.write(to: environment.userData.appendingPathComponent("superdrop/e2e-network-id"), atomically: true, encoding: .utf8)
        }
        if let dir = target.netDir { SuperDropService.shared.e2eMoveNetwork(to: URL(fileURLWithPath: dir, isDirectory: true)) }
        SuperDropVisibilityCenter.shared.networkMayHaveChanged(delay: .milliseconds(200))
        joined.append(target.ssid)
        return nil
    }
}
