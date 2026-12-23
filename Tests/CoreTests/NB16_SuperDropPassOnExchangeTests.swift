import Foundation
import Testing

@testable import SuperExplorerCore

private func id(_ n: UInt8) -> SuperDropID { SuperDropID(bytes: Array(repeating: n, count: 20))! }

@Suite("NB16 · asking through others: ticket binding, addresses, offers and the far computer's place on the map")
struct NB16_SuperDropPassOnExchangeTests {
    @Test func aTicketIsBoundToTheItemsAndBytesOfItsQuestion() {
        let a = SuperDropPassOnTickets.digest(items: 3, bytes: 4096)
        #expect(a.count == 32)
        #expect(a == SuperDropPassOnTickets.digest(items: 3, bytes: 4096))
        #expect(a != SuperDropPassOnTickets.digest(items: 4, bytes: 4096))
        #expect(a != SuperDropPassOnTickets.digest(items: 3, bytes: 4097))
    }

    @Test func anOfferCarriesItsTicketOnTheWireAndAnythingElseIsNoTicket() throws {
        var offer = SuperDropOffer(id: String(repeating: "0a", count: 16), name: "Report.pdf", size: 10, kind: "file")
        #expect(offer.ticket.isEmpty)
        let plain = SuperDropMessages.encode(.offer(offer))
        #expect(!String(decoding: plain, as: UTF8.self).contains("tkt"))
        offer.ticket = String(repeating: "ab", count: 16)
        let wire = SuperDropMessages.encode(.offer(offer))
        guard case .success(.offer(let back)) = SuperDropMessages.decode(wire) else { Issue.record("offer did not decode"); return }
        #expect(back.ticket == offer.ticket)
        // upper case, a wrong length or a non-string is no ticket (never an error)
        for bad in [String(repeating: "AB", count: 16), "abcd", String(repeating: "zz", count: 16)] {
            var changed = offer
            changed.ticket = bad
            let text = String(decoding: SuperDropMessages.encode(.offer(changed)), as: UTF8.self)
            guard case .success(.offer(let parsed)) = SuperDropMessages.decode(Data(text.utf8)) else { Issue.record("no decode"); return }
            #expect(parsed.ticket.isEmpty)
        }
    }

    @Test func addressesAreWrittenAndReadBack() {
        let address = SuperDropPassOnAddress(ipv4: "192.168.1.7")
        #expect(address?.bytes == [192, 168, 1, 7])
        #expect(address?.hostText == "192.168.1.7")
        for bad in ["", "1.2.3", "1.2.3.4.5", "256.1.1.1", "01.2.3.4", "a.b.c.d", "1..3.4"] { #expect(SuperDropPassOnAddress(ipv4: bad) == nil) }
        let six = SuperDropPassOnAddress(bytes: [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
        #expect(six?.hostText == "fe80:0:0:0:0:0:0:1")
    }

    @Test func aFarComputerIsDrawnWhileSomeoneReachesItAndGreyOnlyWhenNobodyDoes() {
        var book = SuperDropPeerBook(me: id(0))
        let hello = SuperDropHello(id: id(1), name: "STUDIO", os: .mac)
        _ = book.markOffline(hello, lastSeen: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(book.peers[id(1)]?.isOffline == true)
        let first = book.setReachedThrough([id(1): (relay: "OFFICE-PC", steps: 2)])
        #expect(first)
        #expect(book.peers[id(1)]?.reachedThrough == "OFFICE-PC" && book.peers[id(1)]?.steps == 2)
        #expect(book.peers[id(1)]?.isOffline == false)
        // nothing changed: nothing to redraw
        let same = book.setReachedThrough([id(1): (relay: "OFFICE-PC", steps: 2)])
        #expect(!same)
        // another relay takes over
        let other = book.setReachedThrough([id(1): (relay: "", steps: 1)])
        #expect(other)
        #expect(book.peers[id(1)]?.reachedThrough == "")
        // the path ends: grey again, with its last-seen date
        let ended = book.setReachedThrough([:])
        #expect(ended)
        #expect(book.peers[id(1)]?.isOffline == true && book.peers[id(1)]?.reachedThrough == nil)
        // a computer that was never seen is not made up
        let unknown = book.setReachedThrough([id(9): (relay: "X", steps: 1)])
        #expect(!unknown)
    }

    @Test func theSentencesAreTheOnesTheRuleBookSays() {
        #expect(SuperDropPassOnText.senderNoNetwork(this: "Mac", other: "Studio iMac") == "There’s no network between this Mac and Studio iMac, so nothing was sent.")
        #expect(SuperDropPassOnText.cannotReach("STUDIO") == "“STUDIO” can’t be reached right now.")
    }
}
