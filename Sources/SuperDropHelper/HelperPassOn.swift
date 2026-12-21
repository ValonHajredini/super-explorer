import Foundation
import SuperExplorerCore

/// NB16 (rule book §23.11): the login helper passes signals on while the app is closed. **It carries and never opens**: an envelope is judged by its outer header only
/// (Core `SuperDropPassOnRelay`), a "who is near" message is tokens and distances, and the helper holds no key and no S — it knows only the tokens in `signal-window.json`.
/// An envelope addressed to THIS Mac is counted and dropped (§23.11: answering one would need this Mac's identity key, which the helper never holds; the sender reads
/// "no answer"). Everything here exists only while the helper passes signals on: any of the switches going off, the Mac sleeping or a network that is Nobody ends it at once.
@MainActor
final class HelperPassOn {
    struct Counts: Equatable {
        var envelopesHeard = 0
        var envelopesPassed = 0
        var envelopesForThisMac = 0
        var nearHeard = 0
        var nearSent = 0
        var linksCut = 0
        var linksRefused = 0
        var silentEvicted = 0
    }

    private(set) var counts = Counts()
    private(set) var active = false
    private(set) var activations = 0
    private var relay = SuperDropPassOnRelay()
    private var far = SuperDropFarBook()
    private var ranges = SuperDropRangeBook()
    private var lastHeard: [String: Date] = [:]
    private var ownTokens: Set<String> = []
    private var ownNow: [UInt8]?
    private var radio: (any HelperRadio)?
    private var holders: [ObjectIdentifier: Holder] = [:]
    private var activePasses = 0
    private var lastNear = Date.distantPast
    private var mode = SuperDropVisibility.nobody
    private var timer: Timer?

    private final class Holder {
        let link: any HelperLink
        var dispatcher = SuperDropPassOnLink.Dispatcher()
        var done = false
        let since = Date()
        init(link: any HelperLink) { self.link = link }
    }

    /// Called at every look with the facts. `radio` is nil when the helper has none; `window` is the one the app wrote.
    func update(active want: Bool, radio: (any HelperRadio)?, window: SuperDropSignalWindow?, mode: SuperDropVisibility) {
        self.mode = mode
        guard want, let radio, let window else {
            stop()
            return
        }
        let unix = Date().timeIntervalSince1970
        ownTokens = window.ownTokens(unix: unix)
        ownNow = window.advertisement(unix: unix).map { Array($0.suffix(SuperDropSignal.advertisedTokenBytes)) }
        if !active || self.radio !== radio {
            active = true
            activations += 1
            self.radio = radio
            radio.onIncomingLink = { [weak self] link in self?.incoming(link) }
            radio.setLinks(true)
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        }
    }

    /// Everything off and forgotten: the tokens heard, the messages learned, the open links. Nothing is written anywhere.
    func stop() {
        guard active || radio != nil else { return }
        active = false
        timer?.invalidate()
        timer = nil
        radio?.setLinks(false)
        radio?.onIncomingLink = nil
        radio = nil
        for holder in holders.values { holder.done = true; holder.link.close() }
        holders = [:]
        far = SuperDropFarBook()
        ranges = SuperDropRangeBook()
        lastHeard = [:]
        activePasses = 0
    }

    /// Any advertisement the radio hears while a burst runs (a stranger's too: only its token and a distance are kept, in memory, for a minute).
    func noteHeard(_ advertisement: [UInt8], rssi: Int) {
        guard active, SuperDropSignal.isSignal(advertisement) else { return }
        let token = SuperDropSignal.hex(advertisement.suffix(SuperDropSignal.advertisedTokenBytes))
        guard !ownTokens.contains(token) else { return }
        if lastHeard[token] == nil, lastHeard.count >= 64 { return }
        ranges.add(speaker: token, rssi: rssi)
        lastHeard[token] = Date()
    }

    // MARK: links

    private func incoming(_ link: any HelperLink) {
        guard active else { link.close(); return }
        // one link that has not shown its first frame is held at a time; a holder silent for half the cut-off is evicted by the next arrival (§23.6, the same Core rule as the app's)
        let silent = holders.values.first { !$0.done }
        switch SuperDropPassOnLink.Admission.decide(silentHolderAge: silent.map { Date().timeIntervalSince($0.since) }) {
        case .take: break
        case .refuse:
            counts.linksRefused += 1
            link.close()
            return
        case .evictSilentAndTake:
            if let silent {
                silent.done = true
                holders[ObjectIdentifier(silent.link)] = nil
                counts.linksCut += 1
                counts.silentEvicted += 1
                silent.link.close()
            }
        }
        let holder = Holder(link: link)
        let key = ObjectIdentifier(link)
        holders[key] = holder
        link.onData = { [weak self, weak holder] bytes in
            MainActor.assumeIsolated {
                guard let self, let holder, !holder.done else { return }
                self.feed(holder, bytes)
            }
        }
        link.onClosed = { [weak self] in MainActor.assumeIsolated { self?.holders[key] = nil } }
        DispatchQueue.main.asyncAfter(deadline: .now() + SuperDropPassOnLink.idleSeconds) { [weak self, weak holder] in
            MainActor.assumeIsolated {
                guard let self, let holder, !holder.done else { return }
                holder.done = true
                self.counts.linksCut += 1
                self.holders[key] = nil
                holder.link.close()
            }
        }
    }

    private func feed(_ holder: Holder, _ bytes: [UInt8]) {
        let key = ObjectIdentifier(holder.link)
        func finish() { holder.done = true; holders[key] = nil; holder.link.close() }
        switch holder.dispatcher.append(bytes) {
        case .needMore, .reading: return
        case .envelope(let envelope):
            finish()
            heard(envelope: envelope)
        case .whoIsNear(let message):
            finish()
            counts.nearHeard += 1
            far.add(message, now: Date())
        case .shareChannel, .close:
            // NB14's share channel is not answered by the helper (§22): the link is closed, as any Mac that is not advertising would
            counts.linksRefused += 1
            finish()
        }
    }

    private func heard(envelope bytes: [UInt8]) {
        counts.envelopesHeard += 1
        let decision = relay.decide(
            bytes, now: Date(), myTokens: ownTokens, passesForOthers: active, nobodyHere: mode == .nobody, anyoneToPassTo: radio != nil)
        switch decision {
        case .open:
            counts.envelopesForThisMac += 1  // not answered (see the type's comment)
        case .pass(let next):
            counts.envelopesPassed += 1
            pass(next)
        case .drop:
            break
        }
    }

    private func pass(_ envelope: SuperDropPassOnEnvelope) {
        let frame = SuperDropPassOnLink.encode(envelope: envelope.bytes)
        let wanted = SuperDropSignal.hex(envelope.header.recipient)
        if lastHeard[wanted] != nil {
            send(frame, toToken: envelope.header.recipient)
            return
        }
        for token in nearest(limit: SuperDropPassOnLimits.concurrentPasses) { send(frame, toToken: token) }
    }

    private func nearest(limit: Int) -> [[UInt8]] {
        var metres: [String: Double] = [:]
        for (token, filter) in ranges.heard { if let d = filter.known { metres[token] = d } }
        let now = Date()
        let tokens = lastHeard.filter { now.timeIntervalSince($0.value) < 60 }.keys.sorted { (metres[$0] ?? 99, $0) < (metres[$1] ?? 99, $1) }
        return tokens.prefix(limit).compactMap { SuperDropSignal.bytes(hex: $0) }
    }

    private func send(_ frame: Data, toToken token: [UInt8], then done: @escaping @MainActor () -> Void = {}) {
        guard active, let radio, activePasses < SuperDropPassOnLimits.concurrentPasses else { return }
        activePasses += 1
        radio.connect(where: { Array($0.suffix(SuperDropSignal.advertisedTokenBytes)) == token }) { [weak self] link in
            guard let self else { return }
            guard let link else { self.activePasses -= 1; return }
            link.send(frame)
            done()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    link.close()
                    self.activePasses -= 1
                }
            }
        }
    }

    // MARK: who is near (§23.6)

    private func tick() {
        guard active else { return }
        let now = Date()
        far.expire(now: now)
        for (token, at) in lastHeard where now.timeIntervalSince(at) > 60 {
            lastHeard[token] = nil
            ranges.forget(speaker: token)
        }
        guard now.timeIntervalSince(lastNear) >= SuperDropWhoIsNear.sendSeconds, let me = ownNow else { return }
        let measured: [(token: [UInt8], metres: Double)] = ranges.heard.compactMap { token, filter in
            guard let d = filter.known, let bytes = SuperDropSignal.bytes(hex: token) else { return nil }
            return (bytes, d)
        }.sorted { $0.metres < $1.metres }
        let learned = far.entries.values.flatMap { $0 }
        guard !(measured.isEmpty && learned.isEmpty) else { return }
        lastNear = now
        let message = SuperDropWhoIsNear.compose(me: me, measured: measured, learned: learned)
        guard let bytes = SuperDropWhoIsNear.encode(message) else { return }
        let frame = SuperDropPassOnLink.encode(whoIsNear: bytes)
        for target in nearest(limit: SuperDropPassOnLimits.concurrentPasses) {
            send(frame, toToken: target) { [weak self] in self?.counts.nearSent += 1 }
        }
    }

    /// Counts only (§23.7): never a name, a token or a message.
    func state() -> [String: Any] {
        [
            "active": active, "activations": activations, "envelopesHeard": counts.envelopesHeard, "envelopesPassed": counts.envelopesPassed,
            "envelopesForThisMac": counts.envelopesForThisMac, "nearHeard": counts.nearHeard, "nearSent": counts.nearSent, "linksCut": counts.linksCut, "silentEvicted": counts.silentEvicted,
            "linksRefused": counts.linksRefused, "tokensHeard": lastHeard.count, "dropped": relay.counts.dropped,
        ]
    }
}
