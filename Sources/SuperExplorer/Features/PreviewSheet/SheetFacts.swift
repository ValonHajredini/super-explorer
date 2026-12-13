import Foundation
import Observation
import SuperExplorerCore

/// What the renderer learned about the workbook it shows (sheet count, a CSV's delimiter and encoding), for the pane's information
/// rows: they read it inside the pane's SwiftUI body, so a row appears the moment the file has been read. Keyed by path and
/// modification date, so a file that changed on disk is not described by what its old self said.
@MainActor
@Observable
final class SheetFacts {
    static let shared = SheetFacts()

    struct Facts: Equatable {
        var sheetCount: Int?
        var delimiter: String?
        var encoding: String?
    }

    private var facts: [String: Facts] = [:]
    private static let limit = 200

    private func key(_ entry: FileEntry) -> String { "\(entry.url.path)|\(entry.modified?.timeIntervalSince1970 ?? 0)" }

    func facts(for entry: FileEntry) -> Facts? { facts[key(entry)] }

    func record(_ new: Facts, for entry: FileEntry) {
        if facts.count >= Self.limit { facts.removeAll() }
        facts[key(entry)] = new
    }

    /// A delimiter in words ("Comma").
    static func delimiterName(_ delimiter: Character) -> String {
        switch delimiter {
        case ",": String(localized: "Comma")
        case ";": String(localized: "Semicolon")
        case "\t": String(localized: "Tab")
        case "|": String(localized: "Pipe")
        default: String(delimiter)
        }
    }
}
