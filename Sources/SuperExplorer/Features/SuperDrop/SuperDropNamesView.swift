import AppKit
import SuperExplorerCore
import SwiftUI

/// The popover's window, kept for the test driver's screenshot (`target: "superdrop-names"`): a SwiftUI popover is a window of its own that the
/// in-process picture of the browser window does not draw.
@MainActor
enum SuperDropNamesWindow {
    static weak var current: NSWindow?
    static func register() { E2EAuxiliaryWindows.register("superdrop-names") { current?.isVisible == true ? current : nil } }
}

private struct SuperDropNamesWindowProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}
    private final class Probe: NSView {
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let window { SuperDropNamesWindow.current = window } }
    }
}

/// "2 names were changed on OFFICE-PC" with **Show** (NB5): the line the sender's map status, the receiver's question card and both TR1 rows carry when
/// the receiving system had to change names (rule book §11). Show opens a popover with the list, old → new, the first 100 and "and N more".
///
/// The two sides read differently (review): the **sender** is told what happened on ANOTHER computer ("5 names were changed on OFFICE-PC"); the
/// **receiver** is looking at its own screen, so it never names itself: "5 names will be changed to fit this computer" (before the answer) and
/// "5 names were changed to fit this computer".
enum SuperDropNamesWords {
    /// How the line reads. `computer`: the receiving computer's name for the sender's side, `nil` on the receiver's own screen; `future`: nothing is
    /// written yet (the question is still open).
    static func line(count: Int, computer: String?, future: Bool) -> String {
        if let computer {
            if future { return count == 1 ? String(localized: "1 name will be changed on \(computer)") : String(localized: "\(count) names will be changed on \(computer)") }
            return count == 1 ? String(localized: "1 name was changed on \(computer)") : String(localized: "\(count) names were changed on \(computer)")
        }
        if future {
            return count == 1 ? String(localized: "1 name will be changed to fit this computer") : String(localized: "\(count) names will be changed to fit this computer")
        }
        return count == 1 ? String(localized: "1 name was changed to fit this computer") : String(localized: "\(count) names were changed to fit this computer")
    }
}

struct SuperDropNamesLine: View {
    let report: SuperDropNamesReport
    /// The receiving computer's name when the line is on the SENDER's screen; `nil` on the receiver's own (it says "this computer").
    let computer: String?
    let future: Bool
    /// The prefix of the identifiers (`superdrop.names:<…>`).
    let identifier: String
    @State private var showing = false

    var body: some View {
        let text = SuperDropNamesWords.line(count: report.count, computer: computer, future: future)
        HStack(spacing: 6) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("\(identifier).line")
            Button(String(localized: "Show")) { showing = true }
                .buttonStyle(.link)
                .controlSize(.small)
                .accessibilityLabel(Text("Show the changed names"))
                .accessibilityIdentifier("\(identifier).show")
                .popover(isPresented: $showing, arrowEdge: .bottom) { SuperDropNamesList(report: report, identifier: identifier) }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The list the popover shows: every changed path, as it was sent and as it is written.
struct SuperDropNamesList: View {
    let report: SuperDropNamesReport
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "Changed names"))
                .font(.headline)
                .padding([.horizontal, .top], 14)
                .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(report.changes.enumerated()), id: \.offset) { index, change in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(change.from)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            Text("→ \(change.to)")
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                        .font(.callout)
                        .textSelection(.enabled)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(Text("\(change.from) became \(change.to)"))
                        .accessibilityIdentifier("\(identifier).row:\(index)")
                    }
                    let more = report.count - report.changes.count
                    if more > 0 {
                        Text(String(localized: "and \(more) more"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("\(identifier).more")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        }
        .frame(width: 340)
        .background(SuperDropNamesWindowProbe())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Changed names"))
        .accessibilityIdentifier("\(identifier).list")
    }
}
