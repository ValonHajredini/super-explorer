import CryptoKit
import Foundation
import Testing

@testable import SuperExplorerCore

/// §23.5: a sealed question that reached its recipient goes through the SAME admitter as a direct one before any card, notification, badge or sound exists.
@Suite("NB16 · a passed-on question meets the same admitter as a direct one")
struct NB16_SuperDropPassOnReceivingTests {
    private func store() -> (SuperDropTrustStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb16-recv-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (SuperDropTrustStore(settings: SettingsStore(userData: root)), root)
    }

    /// A question from a fresh sender to a fresh recipient, opened as the recipient's app opens it.
    private func opened() throws -> SuperDropPassOnMessage.Opened {
        let sender = P256.Signing.PrivateKey()
        let recipient = P256.Signing.PrivateKey()
        let now = Date()
        let sent = UInt32(now.timeIntervalSince1970)
        let q = SuperDropPassOnQuestion(
            identityKey: Array(sender.publicKey.x963Representation), sent: sent, reply: [UInt8](repeating: 3, count: 12), port: 45871, addresses: [], files: 1, totalBytes: 10,
            text: "", name: "OFFICE-PC")
        let unsigned = try #require(q.unsigned())
        let envelope = try SuperDropPassOnMessage.make(
            type: SuperDropPassOn.typeQuestion, number: [UInt8](repeating: 9, count: 16), unsigned: unsigned, sent: sent, recipientToken: [UInt8](repeating: 1, count: 12),
            recipientKey: Array(recipient.publicKey.x963Representation), identity: sender).get()
        return try SuperDropPassOnMessage.open(envelope, identity: recipient, now: now).get()
    }

    @Test func aStrangerIsShown() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let o = try opened()
        guard case .show = SuperDropPassOnReceiving.judge(o, admitter: SuperDropAdmitter(store: store)) else { Issue.record("expected show"); return }
    }

    @Test func aBlockedComputerIsRefusedBeforeAnyCard() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let o = try opened()
        store.update { $0.block(o.sender, name: "X", now: Date()) }
        #expect(SuperDropPassOnReceiving.judge(o, admitter: SuperDropAdmitter(store: store)) == .refusedBlocked)
    }

    @Test func aStrangerOverTheLimitIsRefused() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let o = try opened()
        let admitter = SuperDropAdmitter(store: store, limits: SuperDropStrangerLimits(perComputer: 1))
        guard case .show = SuperDropPassOnReceiving.judge(o, admitter: admitter) else { Issue.record("first is shown"); return }
        guard case .refusedLimited = SuperDropPassOnReceiving.judge(o, admitter: admitter) else { Issue.record("second is limited"); return }
    }

    @Test func aTrustedComputerIsNeverLimited() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let o = try opened()
        store.update { $0.trust(o.sender, name: "OFFICE-PC", now: Date()) }
        let admitter = SuperDropAdmitter(store: store, limits: SuperDropStrangerLimits(perComputer: 1))
        for _ in 0..<5 { guard case .show = SuperDropPassOnReceiving.judge(o, admitter: admitter) else { Issue.record("trusted is shown"); return } }
    }

    @Test func nobodyIsRefusedWhoeverAsks() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let o = try opened()
        store.update { $0.trust(o.sender, name: "OFFICE-PC", now: Date()) }  // even a trusted computer: this Mac shows itself to nobody here
        let admitter = SuperDropAdmitter(store: store, mode: { .nobody })
        guard case .refusedLimited = SuperDropPassOnReceiving.judge(o, admitter: admitter) else { Issue.record("nobody refuses"); return }
    }

    @Test func onlyTrustedSeesOnlyTrusted() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let o = try opened()
        let admitter = SuperDropAdmitter(store: store, mode: { .trusted })
        guard case .refusedLimited = SuperDropPassOnReceiving.judge(o, admitter: admitter) else { Issue.record("a stranger is refused"); return }
        store.update { $0.trust(o.sender, name: "OFFICE-PC", now: Date()) }
        guard case .show = SuperDropPassOnReceiving.judge(o, admitter: admitter) else { Issue.record("a trusted one is shown"); return }
    }

    @Test func aQuestionWhoseKeyIsNotTheSigningKeyIsMalformed() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        var o = try opened()
        o.senderKey = Array(P256.Signing.PrivateKey().publicKey.x963Representation)
        #expect(SuperDropPassOnReceiving.judge(o, admitter: SuperDropAdmitter(store: store)) == .malformed)
    }
}
