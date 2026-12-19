import CryptoKit
import Foundation
import IOKit
import IOKit.ps
import Security
import SystemConfiguration

/// What is kept of this computer's identity: the private key (P-256, 32 raw bytes) and the hardware it was made on (rule book §3.3).
public struct SuperDropStoredIdentity: Codable, Equatable, Sendable {
    public var privateKey: Data
    public var hardwareID: String?
    public init(privateKey: Data, hardwareID: String?) {
        self.privateKey = privateKey
        self.hardwareID = hardwareID
    }
}

/// Where the key lives (`SuperDropKeyStoreChoice`): the Keychain in a build signed with a Team ID (the Developer ID release); a file in
/// the app's own user-data folder in every other build — an ad-hoc development build, which a Keychain item would block with a question
/// after each rebuild — and always under `SE_E2E=1`, so a test never touches the developer's Keychain (and never raises its prompt).
public protocol SuperDropKeyStore: AnyObject {
    /// "keychain" | "file" — what `features.superdrop.keyStore` says.
    var name: String { get }
    /// `nil` = nothing stored yet. Throws when something IS there (or may be) that cannot be read: the caller must NOT make a new key then.
    func load() throws -> SuperDropStoredIdentity?
    func save(_ identity: SuperDropStoredIdentity) throws
}

public struct SuperDropKeyStoreError: Error, CustomStringConvertible {
    public var description: String
    public init(description: String) { self.description = description }
}

/// `<user data>/superdrop/identity.json` (mode 0600 in a 0700 folder): `~/Library/Application Support/Super Explorer/superdrop/identity.json`
/// for a build with no Team ID, `<SE_USER_DATA>/superdrop/identity.json` under e2e.
public final class SuperDropFileKeyStore: SuperDropKeyStore {
    public let name = "file"
    private let url: URL

    public init(folder: URL) { url = folder.appendingPathComponent("superdrop/identity.json") }

    public func load() throws -> SuperDropStoredIdentity? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try JSONDecoder().decode(SuperDropStoredIdentity.self, from: Data(contentsOf: url)) } catch {
            throw SuperDropKeyStoreError(description: "The identity file cannot be read: \(error.localizedDescription)")
        }
    }

    public func save(_ identity: SuperDropStoredIdentity) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // written under a name of its own with mode 0600 from the first byte (the key is never readable by others, not even for a moment),
        // then moved into place in one step: a crash mid-write leaves the old file, never half a key
        let temporary = folder.appendingPathComponent(".identity-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: try JSONEncoder().encode(identity), attributes: [.posixPermissions: 0o600])
        else { throw SuperDropKeyStoreError(description: "The identity file could not be written.") }
        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw SuperDropKeyStoreError(description: "The identity file could not be put in place (error \(code)).")
        }
    }
}

/// One generic-password item in the user's login Keychain: service `app.superexplorer.superdrop.identity`, account `identity`, the
/// JSON of `SuperDropStoredIdentity` as its data. The login keychain (file-based) is used, not the data-protection one: that needs
/// a `keychain-access-groups` entitlement, which an ad-hoc signed development build cannot have (-34018).
///
/// **Used only by a build signed with a Team ID** (`SuperDropKeyStoreChoice`). An item is readable without a question by the app that created it. A **new build of a development
/// (ad-hoc signed) app is a different program to the Keychain** (the ad-hoc identity is the file's hash), so after a rebuild macOS asks
/// once "Super Explorer wants to use your confidential information stored in 'Super Drop' in your keychain" — Deny keeps the old ID
/// untouched (`load` throws, no new key is made over it). A Developer ID build keeps access across updates (same signing identity).
///
/// **NB3b: the login helper reads the same item without a question.** The item's access list (what the Keychain asks about) names the app
/// AND the helper (`trusting`), made when the item is created. Measured on macOS 27.2 with throwaway probes signed by one Developer ID: an
/// item added with `SecAccessCreate(…, [A, B])` is read by A and by B with no prompt, and by a third program of the same team not at all
/// (-25293); an item made with the default access is not readable by B; editing the access list of an existing item
/// (`SecKeychainItemCopyAccess` / `SecACLSetContents` / `SecKeychainItemSetAccess`) HANGS, so an item that exists without the helper is
/// REBUILT instead (`trust(helper:)`: read, add a backup item, delete, add with the list, delete the backup). The helper itself never
/// shows a dialog: it turns Keychain interaction off, so a question it would have raised is an error and the helper stays quiet.
public final class SuperDropKeychainKeyStore: SuperDropKeyStore {
    public let name = "keychain"
    public static let service = "app.superexplorer.superdrop.identity"
    public static let account = "identity"
    private static let backupAccount = "identity-rebuild"
    private let service: String
    /// Other programs the item is readable by (their executables), besides the one that creates it.
    private let trusting: [URL]
    /// The login helper's view of the item: it only ever READS the item the app made. It never shows a Keychain question (interaction is
    /// switched off for the process, so a question it would have raised is an error and the helper stays quiet) and it never writes — not
    /// even to put a key back from the rebuild's backup, which would make the helper the item's owner and shut the app out of it.
    private let readOnly: Bool

    public init(service: String = SuperDropKeychainKeyStore.service, trusting: [URL] = [], readOnly: Bool = false) {
        self.service = service
        self.trusting = trusting
        self.readOnly = readOnly
        if readOnly { Self.disableInteraction() }
    }

    @available(macOS, deprecated: 10.10, message: "The only switch that stops a file keychain's question; nothing newer replaces it")
    private static func disableInteraction() { _ = SecKeychainSetUserInteractionAllowed(false) }

    private func query(account: String = SuperDropKeychainKeyStore.account) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private func read(account: String) throws -> SuperDropStoredIdentity? {
        var request = query(account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else {
            throw SuperDropKeyStoreError(description: "The Keychain would not give the Super Drop key (status \(status)).")
        }
        do { return try JSONDecoder().decode(SuperDropStoredIdentity.self, from: data) } catch {
            throw SuperDropKeyStoreError(description: "The stored Super Drop key cannot be read: \(error.localizedDescription)")
        }
    }

    public func load() throws -> SuperDropStoredIdentity? {
        if let found = try read(account: Self.account) { return found }
        // a rebuild (`trust(helper:)`) that was interrupted between "delete" and "add": the backup is the key, put it back (the app does;
        // the helper never writes: it leaves it to the app, which puts the key back at its next start)
        if readOnly { return nil }
        if let backup = try read(account: Self.backupAccount) {
            try add(backup, account: Self.account, trusting: trusting)
            _ = SecItemDelete(query(account: Self.backupAccount) as CFDictionary)
            return backup
        }
        return nil
    }

    public func save(_ identity: SuperDropStoredIdentity) throws {
        let data = try JSONEncoder().encode(identity)
        let status = SecItemUpdate(query() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SuperDropKeyStoreError(description: "The Keychain would not update the key (status \(status)).") }
        try add(identity, account: Self.account, trusting: trusting)
    }

    private func add(_ identity: SuperDropStoredIdentity, account: String, trusting: [URL]) throws {
        var add = query(account: account)
        add[kSecValueData as String] = try JSONEncoder().encode(identity)
        add[kSecAttrLabel as String] = "Super Drop"
        add[kSecAttrDescription as String] = "Super Explorer: this computer's Super Drop key"
        if let access = Self.access(trusting: trusting) { add[kSecAttrAccess as String] = access }
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw SuperDropKeyStoreError(description: "The Keychain would not store the key (status \(added)).") }
    }

    /// The access list: this program and `trusting`. `SecAccess` / `SecTrustedApplication` are deprecated, but they are the only way to
    /// say "this other program may read this item without a question" for the login keychain (the data-protection keychain's access
    /// groups need an entitlement an ad-hoc development build cannot have); nothing newer replaces them for a file-based item.
    @available(macOS, deprecated: 10.10, message: "Keychain access lists have no replacement for the login keychain")
    private static func access(trusting: [URL]) -> SecAccess? {
        guard !trusting.isEmpty else { return nil }
        var apps: [SecTrustedApplication] = []
        var me: SecTrustedApplication?
        if SecTrustedApplicationCreateFromPath(nil, &me) == errSecSuccess, let me { apps.append(me) }
        for url in trusting {
            var other: SecTrustedApplication?
            if SecTrustedApplicationCreateFromPath(url.path, &other) == errSecSuccess, let other { apps.append(other) }
        }
        var access: SecAccess?
        guard SecAccessCreate("Super Drop" as CFString, apps as CFArray, &access) == errSecSuccess else { return nil }
        return access
    }

    /// Make the helper a program the item may be read by, for an item that was made without it. Rebuilds the item (read, back up, delete,
    /// add with the list, delete the backup); the key's bytes never leave this process. A failure leaves the key readable (the backup is
    /// put back by the next `load`). Called by the app when the switch is turned on and at a launch with the switch on.
    public func trust(helper: URL) throws {
        let current = try read(account: Self.account)
        guard let identity = current else { return }  // nothing yet: `save` will make it with the helper on its list
        _ = SecItemDelete(query(account: Self.backupAccount) as CFDictionary)
        try add(identity, account: Self.backupAccount, trusting: [])
        guard SecItemDelete(query() as CFDictionary) == errSecSuccess else {
            _ = SecItemDelete(query(account: Self.backupAccount) as CFDictionary)
            throw SuperDropKeyStoreError(description: "The Keychain would not let the Super Drop key be rebuilt.")
        }
        var failure: Error?
        for _ in 0..<3 {
            do {
                try add(identity, account: Self.account, trusting: trusting + [helper])
                failure = nil
                break
            } catch { failure = error }
        }
        if let failure { throw failure }  // the backup stays: `load` puts the key back
        _ = SecItemDelete(query(account: Self.backupAccount) as CFDictionary)
    }
}

/// This computer's identity for the session: the key and the ID it gives (rule book §3).
public struct SuperDropIdentity {
    public let key: P256.Signing.PrivateKey
    public let id: SuperDropID
    /// The key was made now (first start, or a clone's new key), not read.
    public let isNew: Bool

    /// Read the key (when it is this machine's), else make one and keep it.
    /// - Throws: when the store holds something it cannot read — a new key would silently replace an ID the user may want back.
    public static func loadOrCreate(store: SuperDropKeyStore, hardwareID: String?) throws -> SuperDropIdentity {
        let stored = try store.load()
        var usable: P256.Signing.PrivateKey?
        if let stored {
            // something is stored but it is no key: never a new key over it (§3.3) — the person may want that ID back
            guard let key = try? P256.Signing.PrivateKey(rawRepresentation: stored.privateKey) else {
                throw SuperDropKeyStoreError(description: "The stored Super Drop key is not a valid key, so it was left alone.")
            }
            usable = key
        }
        let verdict = SuperDropCloneRule.verdict(hasKey: usable != nil, storedHardware: stored?.hardwareID, currentHardware: hardwareID)
        if verdict == .keep, let usable, let id = SuperDropID.make(publicKeyX963: usable.publicKey.x963Representation) {
            // a key stored before the hardware ID could be read: give it its machine now
            if stored?.hardwareID == nil, let hardwareID { try? store.save(SuperDropStoredIdentity(privateKey: usable.rawRepresentation, hardwareID: hardwareID)) }
            return SuperDropIdentity(key: usable, id: id, isNew: false)
        }
        let key = P256.Signing.PrivateKey()
        guard let id = SuperDropID.make(publicKeyX963: key.publicKey.x963Representation) else {
            throw SuperDropKeyStoreError(description: "The new key has no ID.")
        }
        try store.save(SuperDropStoredIdentity(privateKey: key.rawRepresentation, hardwareID: hardwareID))
        return SuperDropIdentity(key: key, id: id, isNew: true)
    }

    /// NB3b: the helper's read — the key when there is one, **never a new one** (a second ID for this computer is the one thing the
    /// helper must not make). `nil` = the app has not made an identity yet.
    public static func loadExisting(store: SuperDropKeyStore, hardwareID: String?) throws -> SuperDropIdentity? {
        guard let stored = try store.load() else { return nil }
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: stored.privateKey),
            let id = SuperDropID.make(publicKeyX963: key.publicKey.x963Representation)
        else { throw SuperDropKeyStoreError(description: "The stored Super Drop key is not a valid key, so it was left alone.") }
        // a copy of the disk on another Mac: the app makes the new key; the helper stays out of it
        guard SuperDropCloneRule.verdict(hasKey: true, storedHardware: stored.hardwareID, currentHardware: hardwareID) == .keep else { return nil }
        return SuperDropIdentity(key: key, id: id, isNew: false)
    }
}

/// What the Mac itself says about itself (rule book §3.3, §2.2).
public enum SuperDropMachine {
    /// The hardware UUID (`IOPlatformUUID`): the same for every copy of the app on this Mac, different on another one — what tells a cloned
    /// disk from the original. `nil` when it cannot be read.
    public static func hardwareID(environment: AppEnvironment) -> String? {
        if environment.isE2E, let override = environment.superDropHardwareID { return override }
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/")
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        let value = IORegistryEntryCreateCFProperty(entry, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return value as? String
    }

    /// "Anna's MacBook Pro": the name in System Settings ▸ General ▸ Sharing.
    public static func computerName(environment: AppEnvironment) -> String {
        if environment.isE2E, let name = environment.superDropName { return name }
        if let name = SCDynamicStoreCopyComputerName(nil, nil) as String?, !name.isEmpty { return name }
        return Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }

    /// The model hint `md`: "MacBook" for a Mac that has a battery, else "Mac" (an Apple silicon Mac's `hw.model` — "Mac15,6" — says nothing).
    public static func modelHint() -> String {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return "Mac" }
        for source in list {
            if let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            {
                return "MacBook"
            }
        }
        return "Mac"
    }

    /// The key store the build uses: the Keychain only for a Team-ID-signed build (a rebuild of an ad-hoc one would raise a Keychain
    /// question every time), never in a test. `helper` = the login helper's executable, trusted by the Keychain item.
    public static func keyStore(environment: AppEnvironment, teamID: String?, helper: URL? = nil, forHelper: Bool = false) -> SuperDropKeyStore {
        switch SuperDropKeyStoreChoice.choose(isE2E: environment.isE2E, teamID: environment.isE2E ? nil : teamID) {
        case .keychain: SuperDropKeychainKeyStore(trusting: helper.map { [$0] } ?? [], readOnly: forHelper)
        case .file: SuperDropFileKeyStore(folder: environment.userData)
        }
    }
}
