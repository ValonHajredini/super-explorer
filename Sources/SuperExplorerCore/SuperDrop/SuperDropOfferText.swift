import Foundation

/// The words about what an offer holds (NB4, rule book §9.4), shared by the question card, the notification and the helper's menu. Every
/// name is the sender's text: it is reduced to a plain name here (`SuperDropReceiving.safeName`), so nothing on a card can look like another file.
public enum SuperDropOfferText {
    /// "a file" for one file, else "1,000 items" (files plus folders; a folder counts as one item and so does each file in it).
    public static func what(_ offer: SuperDropOffer) -> String {
        offer.isOneFile ? String(localized: "a file") : Formatting.itemCount(offer.itemCount)
    }

    /// The title of the question: "“Maya’s MacBook” wants to send you 1,000 items".
    public static func question(sender: String, offer: SuperDropOffer) -> String {
        let what = what(offer)
        return String(localized: "“\(sender)” wants to send you \(what)")
    }

    /// The top-level names the offer lists, plain (at most 20), each with whether it is a folder.
    public static func topNames(_ offer: SuperDropOffer) -> [(name: String, isFolder: Bool)] {
        offer.items.map { (SuperDropReceiving.safeName($0.name), $0.isFolder) }
    }

    /// "Photos, notes.txt and 5 more" — at most `limit` names (a folder keeps its name only: the card marks it with its icon).
    public static func nameList(_ offer: SuperDropOffer, limit: Int = 3) -> String {
        let names = topNames(offer).map(\.name)
        let shown = names.prefix(limit).joined(separator: ", ")
        let more = max(0, offer.top - min(limit, names.count))
        return more == 0 ? shown : String(localized: "\(shown) and \(more) more")
    }

    /// "Photos, notes.txt and 5 more · 1.2 GB" (a notification's second line; one file: "Report.pdf · 2.4 MB").
    public static func detail(_ offer: SuperDropOffer) -> String {
        SuperDropNotificationText.detail(name: nameList(offer), size: offer.size)
    }

    /// "2 links were not sent" — or `nil` when the sender left none out (§9.9).
    public static func links(_ offer: SuperDropOffer) -> String? { links(count: offer.links) }

    public static func links(count: Int) -> String? {
        switch count {
        case ..<1: nil
        case 1: String(localized: "1 link was not sent")
        default: String(localized: "\(count) links were not sent")
        }
    }

    /// What one name stands for in a sentence after the transfer: the name of the one thing that was picked ("Photos"), else "3 items"
    /// (the number of top-level items).
    public static func label(_ offer: SuperDropOffer) -> String {
        offer.top == 1 ? SuperDropReceiving.safeName(offer.name) : Formatting.itemCount(offer.top)
    }
}
