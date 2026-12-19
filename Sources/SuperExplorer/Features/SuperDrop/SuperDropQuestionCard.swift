import AppKit
import SuperExplorerCore
import SwiftUI
import UniformTypeIdentifiers

/// "“Maya’s MacBook Pro” wants to send you a file": who, what and how big, with Decline and Accept (NB2). It sits at the top of the
/// transfers popover (`.popover`) and, when the Super Drop map is open, over the bottom of the map (`.map`, on glass). Both are one view
/// of one `SuperDropIncoming`: answering in either answers the question everywhere.
struct SuperDropQuestionCard: View {
    enum Style: String { case popover, map }

    let question: SuperDropIncoming
    let style: Style

    private var prefix: String { "superdrop.question.\(style.rawValue)" }

    var body: some View {
        content
            .padding(style == .map ? 16 : 14)
            .frame(width: style == .map ? 460 : 360, alignment: .leading)
            .modifier(CardBackground(isMap: style == .map))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Question: \(question.questionTitle)"))
            .accessibilityIdentifier(prefix)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                SuperDropPicture(id: question.from.id)
                    .frame(width: 30, height: 30)
                    .padding(7)
                    .background(.quaternary, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(question.questionTitle)
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(prefix).title")
                    Text(SuperDropMapView.systemName(question.from.os) + " · " + question.from.id.shortString)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("\(prefix).from")
                }
            }
            HStack(spacing: 10) {
                Image(nsImage: Self.icon(forName: question.displayName))
                    .resizable()
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                Text(Self.detail(name: question.displayName, size: question.offer.size))
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("\(prefix).detail")
            }
            if !question.hasRoom {
                Text("There isn’t enough space on this Mac for this file.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(prefix).no-room")
            }
            HStack {
                Spacer()
                if question.hasRoom {
                    Button(String(localized: "Decline")) { question.decline(via: style == .map ? .card : .popover) }
                        .accessibilityIdentifier("\(prefix).decline")
                    Button(String(localized: "Accept")) { question.accept(via: style == .map ? .card : .popover) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("\(prefix).accept")
                } else {
                    Button(String(localized: "OK")) { question.dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("\(prefix).dismiss")
                }
            }
        }
    }

    /// "Report.pdf · 2.4 MB"
    static func detail(name: String, size: Int64) -> String {
        name + " · " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    /// The icon of the file's kind (by its extension): the system's, as Finder draws it.
    static func icon(forName name: String) -> NSImage {
        let ext = (name as NSString).pathExtension
        let type = UTType(filenameExtension: ext) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

/// The card's ground: glass on macOS 26 when it floats over the map; the popover's own material is its ground in the popover.
private struct CardBackground: ViewModifier {
    let isMap: Bool

    func body(content: Content) -> some View {
        if isMap {
            if #available(macOS 26, *) {
                content.glassEffect(.regular, in: .rect(cornerRadius: 18))
            } else {
                content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.separator, lineWidth: 0.5))
            }
        } else {
            content
        }
    }
}

// MARK: sending

enum SuperDropSend {
    /// Choose one file for `peer` (the panel as a sheet on the window that has the map), then offer it.
    @MainActor static func choose(for peer: SuperDropID) {
        let service = SuperDropService.shared
        guard let found = service.peers.first(where: { $0.id == peer }) else { return }
        let environment = AppServices.shared.environment
        if environment.isE2E {
            // a test answers the panel from a file (`{"path": …}` or `{"cancel": true}`); it is read once
            let answer = environment.userData.appendingPathComponent("e2e-superdrop-pick.json")
            guard let data = try? Data(contentsOf: answer), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            try? FileManager.default.removeItem(at: answer)
            if json["cancel"] as? Bool == true { return }
            guard let path = json["path"] as? String else { return }
            send(URL(fileURLWithPath: path), to: found)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a file to send to “\(found.hello.name)”.")
        panel.prompt = String(localized: "Send")
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            send(url, to: found)
        }
        if let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.windowController is BrowserWindowController }) {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(panel.runModal())
        }
    }

    @MainActor static func send(_ file: URL, to peer: SuperDropPeer) {
        let service = SuperDropService.shared
        SuperDropExchanges.shared.send(file: file, to: peer, endpoint: service.endpoint(of: peer.id), service: service)
    }
}
