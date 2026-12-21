import CryptoKit
import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("NB16 · the public key a trust entry keeps")
struct NB16_SuperDropTrustKeyTests {
    static func identity() -> (key: [UInt8], id: SuperDropID) {
        let private_ = P256.Signing.PrivateKey()
        let key = Array(private_.publicKey.x963Representation)
        return (key, SuperDropID.make(publicKeyX963: Data(key))!)
    }

    @Test func aKeyThatHashesToTheIDIsKept() {
        let a = Self.identity()
        var book = SuperDropTrustBook()
        book.trust(a.id, name: "Anna", now: Date(), key: a.key)
        #expect(book.trustedEntry(a.id)?.key == a.key)
    }

    @Test func aKeyThatDoesNotHashToTheIDIsRefused() {
        let a = Self.identity(), other = Self.identity()
        var book = SuperDropTrustBook()
        book.trust(a.id, name: "Anna", now: Date(), key: other.key)
        #expect(book.trustedEntry(a.id)?.key == nil)
        // nor later, through the line's own proof
        book.trust(a.id, name: "Anna", now: Date())
        let refused = book.noteKey(a.id, key: other.key)
        #expect(!refused)
        #expect(book.trustedEntry(a.id)?.key == nil)
        let taken = book.noteKey(a.id, key: a.key)
        #expect(taken)
        #expect(book.trustedEntry(a.id)?.key == a.key)
    }

    @Test func aWrongLengthOrWrongFormIsRefused() {
        let a = Self.identity()
        #expect(SuperDropTrustEntry.checked(Array(a.key.dropLast()), for: a.id) == nil)
        var bad = a.key
        bad[0] = 3
        #expect(SuperDropTrustEntry.checked(bad, for: a.id) == nil)
        #expect(SuperDropTrustEntry.checked(nil, for: a.id) == nil)
    }

    @Test func theKeyGoesWithTheEntryOnBlockAndOnStopTrusting() {
        let a = Self.identity()
        var book = SuperDropTrustBook()
        book.trust(a.id, name: "Anna", now: Date(), key: a.key)
        book.block(a.id, name: "Anna", now: Date())
        #expect(book.blocked.first?.key == nil)  // a blocked computer is never sealed to: no key is kept for it
        #expect(book.trusted.isEmpty)
        let noted = book.noteKey(a.id, key: a.key)
        #expect(!noted)  // nor does a line from a blocked computer give it one
        #expect(book.blocked.first?.key == nil)
        book.trust(a.id, name: "Anna", now: Date())
        #expect(book.trustedEntry(a.id)?.key == nil)  // trusted again: it has the key of the line that makes the trust, nothing from before
        book.noteKey(a.id, key: a.key)
        book.stopTrusting(a.id)
        #expect(book.trustedEntry(a.id) == nil)
    }

    @Test func theKeySurvivesTheFileAndAFileFromBeforeHasNone() throws {
        let a = Self.identity()
        var book = SuperDropTrustBook()
        book.trust(a.id, name: "Anna", now: Date(timeIntervalSince1970: 1_000), key: a.key)
        let data = try JSONEncoder().encode(book)
        let back = try JSONDecoder().decode(SuperDropTrustBook.self, from: data)
        #expect(back.trustedEntry(a.id)?.key == a.key)
        // before NB16: no "key"
        let old = "{\"trusted\":[{\"id\":\"\(a.id.string)\",\"name\":\"Anna\",\"since\":5}],\"blocked\":[]}"
        let oldBook = try JSONDecoder().decode(SuperDropTrustBook.self, from: Data(old.utf8))
        #expect(oldBook.trustedEntry(a.id) != nil)
        #expect(oldBook.trustedEntry(a.id)?.key == nil)
        // a file whose key is somebody else's reads as no key, the entry stays
        let other = Self.identity()
        let lying = "{\"trusted\":[{\"id\":\"\(a.id.string)\",\"name\":\"Anna\",\"since\":5,\"key\":\"\(SuperDropHex.encode(other.key))\"}],\"blocked\":[]}"
        let lyingBook = try JSONDecoder().decode(SuperDropTrustBook.self, from: Data(lying.utf8))
        #expect(lyingBook.trustedEntry(a.id) != nil)
        #expect(lyingBook.trustedEntry(a.id)?.key == nil)
    }
}
