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
                    HStack(spacing: 5) {
                        Text(SuperDropMapView.systemName(question.from.os) + " · " + question.from.id.shortString)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("\(prefix).from")
                        if isTrusted {
                            SuperDropTrustedSeal()
                                .accessibilityIdentifier("\(prefix).trusted")
                        }
                    }
                }
            }
            if question.offer.isOneFile {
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
            } else {
                itemList
            }
            if let links = SuperDropOfferText.links(question.offer) {
                Text(links)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("\(prefix).links")
            }
            if let names = question.names {
                SuperDropNamesLine(
                    report: names, computer: nil, future: question.state == .asking, identifier: "\(prefix).names")
            }
            if let limit = question.tooLargeLimit {
                let size = ByteCountFormatter.string(fromByteCount: limit, countStyle: .binary)
                Text("A file is bigger than this Mac’s disk can store (over \(size)).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(prefix).too-large")
            } else if !question.hasRoom {
                Text(question.offer.isOneFile ? "There isn’t enough space on this Mac for this file." : "There isn’t enough space on this Mac for these files.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(prefix).no-room")
            }
            trustBlock
            HStack {
                if !isTrusted {
                    Button(String(localized: "Block")) { SuperDropTrust.shared.blockComputer(question.from.id) }
                        .help(String(localized: "Refuse this computer’s questions from now on"))
                        .accessibilityIdentifier("\(prefix).block")
                }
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

    private var trust: SuperDropTrust { SuperDropTrust.shared }
    private var isTrusted: Bool { trust.isTrusted(question.from.id) }

    /// NB7 (§14): the warning for a computer that is dressed as one the person trusts, and the code both screens must show.
    @ViewBuilder private var trustBlock: some View {
        if let trusted = trust.lookalike(of: question.from.id, name: question.from.name) {
            Label(SuperDropTrustText.lookalikeWarning(trustedName: trusted), systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(Color.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("\(prefix).lookalike")
        }
        if let pairing = trust.pairing(with: question.from.id) {
            if pairing.isActive, !isTrusted, let code = pairing.code {
                VStack(alignment: .leading, spacing: 8) {
                    Text(SuperDropTrustText.codeLine(code: code, computer: question.from.name))
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(prefix).code")
                    if pairing.waitsForThem {
                        Text(SuperDropTrustText.waitingForThem(computer: question.from.name))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("\(prefix).waiting")
                    } else {
                        HStack {
                            Button(String(localized: "They don’t match")) { pairing.press(false) }
                                .accessibilityIdentifier("\(prefix).no-match")
                            Button(String(localized: "They match")) { pairing.press(true) }
                                .accessibilityIdentifier("\(prefix).match")
                        }
                    }
                }
            } else if let message = pairing.message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(prefix).pair-message")
            }
        }
    }

    /// The top-level names of a transfer of several items (a folder is shown as a folder), then "and 12 more" and the total size.
    private var itemList: some View {
        let shown = Array(SuperDropOfferText.topNames(question.offer).prefix(Self.shownNames))
        let more = max(0, question.offer.top - shown.count)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 8) {
                    Image(nsImage: item.isFolder ? NSWorkspace.shared.icon(for: .folder) : Self.icon(forName: item.name))
                        .resizable()
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("\(prefix).item")
            }
            if more > 0 {
                Text(String(localized: "and \(more) more"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("\(prefix).more")
            }
            // "1,030 items · 963 KB": what it all adds up to (the names above are only the top level)
            Text(Formatting.itemCount(question.offer.itemCount) + " · " + ByteCountFormatter.string(fromByteCount: question.offer.size, countStyle: .file))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("\(prefix).detail")
        }
    }

    /// How many names the card lists before "and N more".
    static let shownNames = 5

    /// "Report.pdf · 2.4 MB"
    static func detail(name: String, size: Int64) -> String {
        SuperDropNotificationText.detail(name: name, size: size)
    }

    /// The icon of the file's kind (by its extension): the system's, as Finder draws it.
    static func icon(forName name: String) -> NSImage {
        let ext = (name as NSString).pathExtension
        let type = UTType(filenameExtension: ext) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

/// The card's ground: glass on macOS 26 when it floats over the map; the popover's own material is its ground in the popover.
struct CardBackground: ViewModifier {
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
    /// Choose files and folders for `peer` (the panel as a sheet on the window that has the map), then offer them as one transfer.
    @MainActor static func choose(for peer: SuperDropID) {
        let service = SuperDropService.shared
        guard let found = service.peers.first(where: { $0.id == peer }), !found.isOffline else { return }  // NB10: a grey computer cannot be sent to
        guard service.incompatibility(of: peer) == nil else { return }  // NB12 (§19.6): a computer that needs an update is not asked anything
        let environment = AppServices.shared.environment
        if environment.isE2E {
            // a test answers the panel from a file (`{"paths": […]}`, `{"path": …}` or `{"cancel": true}`); it is read once
            let answer = environment.userData.appendingPathComponent("e2e-superdrop-pick.json")
            guard let data = try? Data(contentsOf: answer), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            try? FileManager.default.removeItem(at: answer)
            if json["cancel"] as? Bool == true { return }
            var paths = json["paths"] as? [String] ?? []
            if let path = json["path"] as? String { paths.append(path) }
            guard !paths.isEmpty else { return }
            send(paths.map { URL(fileURLWithPath: $0) }, to: found)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose files and folders to send to “\(found.hello.name)”.")
        panel.prompt = String(localized: "Send")
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            send(panel.urls, to: found)
        }
        if let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.windowController is BrowserWindowController }) {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(panel.runModal())
        }
    }

    @MainActor static func send(_ files: [URL], to peer: SuperDropPeer) {
        let service = SuperDropService.shared
        SuperDropExchanges.shared.send(files: files, to: peer, endpoint: service.endpoint(of: peer.id), service: service)
    }
}
