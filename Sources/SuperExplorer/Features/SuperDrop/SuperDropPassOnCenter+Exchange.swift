import CryptoKit
import Foundation
import Network
import SuperExplorerCore

// NB16 (rule book §23.5–§23.8): asking a far computer. The sealed question goes out over Bluetooth, the far computer opens it, runs the SAME admitter as a direct
// question, shows the ordinary card, and on Accept answers (sealed) with a one-time ticket if it can reach this Mac over a network. The files travel the ordinary
// TLS line; the ticket spares the second question. The computers in between never open anything (`SuperDropPassOnCenter.heard(envelope:)`).

extension SuperDropPassOnCenter {
    nonisolated static func random16() -> [UInt8] { (0..<16).map { _ in UInt8.random(in: 0...255) } }

    // MARK: routing (§23.8)

    /// Network first: this is asked only when the computer is not on the map by the network (the caller has checked). Says why in `lastRoute` when it is not possible.
    func route(to id: SuperDropID) -> SuperDropPassOnRoute {
        let reach = reachedNow[id]
        let haveKey = SuperDropTrust.shared.key(of: id) != nil
        let route = SuperDropPassOnRoute.choose(
            onNetwork: false, passedOn: reach.map { ($0.token, $0.steps) }, haveKey: haveKey, helpAllowed: helpAllowedToUse)
        switch route {
        case .passOn: lastRoute = "passOn"
        case .network: lastRoute = "network"
        case .unreachable:
            if reach == nil { lastRoute = "not reached through anyone" }
            else if !helpAllowedToUse { lastRoute = "this Mac does not help pass on" }
            else { lastRoute = "no key stored" }
        }
        return route
    }

    // MARK: addresses

    /// This Mac's addresses for the other computer to try (§23.8). Under e2e `SE_SUPERDROP_PASSON_ADDRESSES` decides: `none` = nothing, `loopback` = 127.0.0.1, unset = the real ones.
    func ownAddresses() -> [SuperDropPassOnAddress] {
        let environment = AppServices.shared.environment
        let texts: [String]
        switch environment.isE2E ? environment.superDropPassOnAddresses : nil {
        case "none": texts = []
        case "loopback": texts = ["127.0.0.1"]
        default: texts = SuperDropMyAddress.lanIPv4s()
        }
        return Array(texts.compactMap { SuperDropPassOnAddress(ipv4: $0) }.prefix(SuperDropPassOnQuestion.maxAddresses))
    }

    private func clip(_ text: String, bytes limit: Int) -> String {
        var out = ""
        for character in text {
            if out.utf8.count + String(character).utf8.count > limit { break }
            out.append(character)
        }
        return out
    }

    /// The first road that really reaches `peer` as that very computer: the map's endpoint when it is on the map, else one of the addresses the other side gave.
    func findRoad(to peer: SuperDropID, addresses: [SuperDropPassOnAddress], port: UInt16, completion: @escaping @MainActor (NWEndpoint?) -> Void) {
        let service = SuperDropService.shared
        if let known = service.endpoint(of: peer) {
            completion(known)
            return
        }
        var candidates: [NWEndpoint] = []
        if port != 0 {
            for a in addresses {
                guard let p = NWEndpoint.Port(rawValue: port) else { continue }
                candidates.append(NWEndpoint.hostPort(host: NWEndpoint.Host(a.hostText), port: p))
            }
        }
        func next(_ rest: ArraySlice<NWEndpoint>) {
            guard let first = rest.first else {
                completion(nil)
                return
            }
            service.probeRoad(to: first, expecting: peer) { ok in
                if ok { completion(first) } else { next(rest.dropFirst()) }
            }
        }
        next(candidates[...])
    }

    // MARK: sending a question

    /// Seal the question of `model` to the far computer's token and hand it on. `false` = it could not be made (the caller says so).
    func sendQuestion(for model: SuperDropOutgoing, offer: SuperDropOffer, token: [UInt8]) -> Bool {
        let service = SuperDropService.shared
        guard let me = service.me, let identity = service.identityKey, let key = SuperDropTrust.shared.key(of: model.to.id),
            let reply = SuperDropBluetoothCenter.shared.ownTokenNow
        else { return false }
        let now = Date()
        ownSends.removeAll { now.timeIntervalSince($0) >= 60 }
        guard ownSends.count < SuperDropPassOnLimits.ownPerMinute else { return false }
        let sentAt = UInt32(clamping: Int(now.timeIntervalSince1970))
        let question = SuperDropPassOnQuestion(
            identityKey: Array(identity.publicKey.x963Representation), sent: sentAt, reply: reply, port: service.linePort ?? 0, addresses: ownAddresses(),
            files: UInt32(clamping: offer.top), totalBytes: UInt64(max(0, offer.size)), text: clip(SuperDropOfferText.label(offer), bytes: SuperDropPassOnQuestion.maxTextBytes),
            name: clip(me.name, bytes: SuperDropPassOnQuestion.maxNameBytes))
        guard let unsigned = question.unsigned() else { return false }
        let number = Self.random16()
        guard
            case .success(let envelope) = SuperDropPassOnMessage.make(
                type: SuperDropPassOn.typeQuestion, number: number, unsigned: unsigned, sent: sentAt, recipientToken: token, recipientKey: key, identity: identity)
        else { return false }
        ownSends.append(now)
        _ = relay.seen.insert(number, now: now)  // an echo of this very message is a duplicate, not news
        sent[SuperDropSignal.hex(number)] = SentQuestion(
            number: number, peer: model.to.id, model: model, expires: now.addingTimeInterval(Double(SuperDropReceiving.answerSeconds) + 10), files: question.files,
            totalBytes: question.totalBytes)
        exchangeCounts.questionsSent += 1
        pass(envelope, bluetooth: SuperDropBluetoothCenter.shared)
        return true
    }

    // MARK: opening an envelope addressed to this Mac (§23.4)

    func open(_ envelope: SuperDropPassOnEnvelope) {
        guard let identity = SuperDropService.shared.identityKey else { return }
        let now = Date()
        let opened: SuperDropPassOnMessage.Opened
        switch SuperDropPassOnMessage.open(envelope, identity: identity, now: now) {
        case .failure(let error):
            exchangeCounts.badEnvelopes += 1
            if error == .expired { exchangeCounts.expired += 1 }
            return
        case .success(let value): opened = value
        }
        guard replay.insert(opened.number, now: now) else {
            exchangeCounts.replayRefused += 1
            return
        }
        switch opened.type {
        case SuperDropPassOn.typeQuestion: question(opened, now: now)
        case SuperDropPassOn.typeAnswer: answer(opened, now: now)
        default: exchangeCounts.badEnvelopes += 1
        }
    }

    private func question(_ opened: SuperDropPassOnMessage.Opened, now: Date) {
        guard let q = SuperDropPassOnQuestion.parse(unsigned: opened.unsigned), q.identityKey == opened.senderKey else {
            exchangeCounts.badEnvelopes += 1
            return
        }
        exchangeCounts.questionsGot += 1
        let trust = SuperDropTrust.shared
        // the same admitter as a direct question (§14, §16): a blocked or limited computer is refused without a word, as a direct one is answered `busy`
        guard SuperDropVisibilityCenter.currentMode != .nobody else {
            exchangeCounts.refusedLimited += 1
            return
        }
        switch trust.admitter.admit(opened.sender) {
        case .blocked:
            exchangeCounts.refusedBlocked += 1
            trust.refused(.blocked)
            return
        case .limited(let wait):
            exchangeCounts.refusedLimited += 1
            trust.refused(.limited(waitSeconds: wait))
            return
        case .show: break
        }
        trust.noteKey(opened.sender, key: opened.senderKey)  // a computer this Mac trusts proves its key on this authenticated message too (§14.12)
        let number = SuperDropSignal.hex(opened.number)
        let ask = AskedQuestion(
            number: opened.number, sender: opened.sender, senderName: q.name, senderKey: opened.senderKey, reply: q.reply, port: q.port, addresses: q.addresses,
            files: q.files, totalBytes: q.totalBytes, text: q.text, arrived: now)
        asked[number] = ask
        SuperDropExchanges.shared.passedOnQuestionArrived(ask, number: number)
    }

    private func answer(_ opened: SuperDropPassOnMessage.Opened, now: Date) {
        guard let a = SuperDropPassOnAnswer.parse(unsigned: opened.unsigned), a.identityKey == opened.senderKey else {
            exchangeCounts.badEnvelopes += 1
            return
        }
        let number = SuperDropSignal.hex(a.question)
        guard let question = sent[number], question.peer == opened.sender, question.expires > now else {
            exchangeCounts.badEnvelopes += 1
            return
        }
        sent[number] = nil
        exchangeCounts.answersGot += 1
        guard let model = question.model else { return }
        let exchanges = SuperDropExchanges.shared
        switch a.verdict {
        case .decline: exchanges.passedOnDeclined(model)
        case .noRoad:
            exchangeCounts.noRoad += 1
            let sentence = SuperDropPassOnText.senderNoNetwork(this: String(localized: "Mac"), other: model.to.name)
            lastSentence = sentence
            exchanges.passedOnNoRoad(model, sentence: sentence)
        case .accept:
            findRoad(to: opened.sender, addresses: a.addresses, port: a.port) { [weak model] endpoint in
                guard let model else { return }
                if let endpoint { exchanges.passedOnAccepted(model, endpoint: endpoint, ticket: a.ticket) }
                else {
                    let sentence = SuperDropPassOnText.senderNoNetwork(this: String(localized: "Mac"), other: model.to.name)
                    self.lastSentence = sentence
                    exchanges.passedOnNoRoad(model, sentence: sentence)
                }
            }
        }
    }

    // MARK: the far side answers (§23.6)

    /// The person said yes to a passed-on question: look for a road to the sender; answer with a ticket, or say there is no network.
    func accepted(number: String, finished: @escaping @MainActor (_ road: Bool, _ sentence: String?) -> Void) {
        guard let ask = asked[number] else {
            finished(false, nil)
            return
        }
        findRoad(to: ask.sender, addresses: ask.addresses, port: ask.port) { [weak self] endpoint in
            guard let self else { return }
            let name = ask.senderName.isEmpty ? SuperDropName.fallback(for: ask.sender) : ask.senderName
            if endpoint == nil {
                self.exchangeCounts.noRoad += 1
                self.reply(to: ask, verdict: .noRoad, ticket: [UInt8](repeating: 0, count: 16))
                let sentence = SuperDropPassOnText.receiverNoNetwork(this: String(localized: "Mac"), other: name)
                self.lastSentence = sentence
                finished(false, sentence)
                return
            }
            let digest = SuperDropPassOnTickets.digest(items: ask.files, bytes: ask.totalBytes)
            let ticket = Self.ticketBox.withLock { $0.make(sender: ask.sender, digest: digest, now: Date(), random: Self.random16()) } ?? [UInt8](repeating: 0, count: 16)
            self.exchangeCounts.ticketsMade += 1
            self.reply(to: ask, verdict: .accept, ticket: ticket)
            finished(true, nil)
        }
    }

    func declined(number: String) {
        guard let ask = asked[number] else { return }
        reply(to: ask, verdict: .decline, ticket: [UInt8](repeating: 0, count: 16))
    }

    private func reply(to ask: AskedQuestion, verdict: SuperDropPassOnAnswer.Verdict, ticket: [UInt8]) {
        asked[SuperDropSignal.hex(ask.number)] = nil
        let service = SuperDropService.shared
        guard let identity = service.identityKey else { return }
        let sentAt = UInt32(clamping: Int(Date().timeIntervalSince1970))
        let answer = SuperDropPassOnAnswer(
            identityKey: Array(identity.publicKey.x963Representation), sent: sentAt, question: ask.number, verdict: verdict, ticket: ticket, port: service.linePort ?? 0,
            addresses: verdict == .accept ? ownAddresses() : [])
        guard let unsigned = answer.unsigned() else { return }
        let number = Self.random16()
        guard
            case .success(let envelope) = SuperDropPassOnMessage.make(
                type: SuperDropPassOn.typeAnswer, number: number, unsigned: unsigned, sent: sentAt, recipientToken: ask.reply, recipientKey: ask.senderKey, identity: identity)
        else { return }
        _ = relay.seen.insert(number, now: Date())
        exchangeCounts.answersSent += 1
        pass(envelope, bluetooth: SuperDropBluetoothCenter.shared)
    }

    /// A ticket a direct line presents with its first question (§23.8): spent once, for this sender and the offer it was made for.
    func spendTicket(_ hex: String, sender: SuperDropID, items: UInt32, bytes: UInt64) -> Bool {
        guard !hex.isEmpty, let ticket = SuperDropSignal.bytes(hex: hex), ticket.count == 16 else { return false }
        let digest = SuperDropPassOnTickets.digest(items: items, bytes: bytes)
        let ok = Self.ticketBox.withLock { $0.spend(ticket, sender: sender, digest: digest, now: Date()) }
        if ok { exchangeCounts.ticketsSpent += 1 }
        return ok
    }

    // MARK: time

    func expireSent(now: Date) {
        for (number, question) in sent where question.expires <= now || question.model == nil || question.model?.isActive == false {
            sent[number] = nil
            if let model = question.model, model.isActive { SuperDropExchanges.shared.passedOnNoAnswer(model) }
        }
        for (number, ask) in asked where now.timeIntervalSince(ask.arrived) > Double(SuperDropReceiving.answerSeconds) {
            asked[number] = nil
            SuperDropExchanges.shared.passedOnExpired(number: number)
        }
    }

    // MARK: test state

    var exchangeState: [String: Any] {
        let c = exchangeCounts
        return [
            "exchange": [
                "questionsSent": c.questionsSent, "answersGot": c.answersGot, "questionsGot": c.questionsGot, "answersSent": c.answersSent, "noRoad": c.noRoad,
                "refusedBlocked": c.refusedBlocked, "refusedLimited": c.refusedLimited, "replayRefused": c.replayRefused, "badEnvelopes": c.badEnvelopes,
                "ticketsMade": c.ticketsMade, "ticketsSpent": c.ticketsSpent, "expired": c.expired, "pending": sent.count, "asking": asked.count,
                "tickets": Self.ticketBox.withLock { $0.count }, "route": lastRoute, "sentence": lastSentence,
            ] as [String: Any]
        ]
    }
}
