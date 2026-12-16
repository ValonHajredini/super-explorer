import AppKit
import SuperExplorerCore
import SwiftUI

/// What the Welcome window shows: the step, and the bar at the bottom (Skip, the dots, Back, Continue). The window is the same size on every
/// step, so nothing jumps when Continue is pressed.
struct WelcomeRootView: View {
    private let flow = WelcomeFlow.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Left and right margin of everything inside.
    static let margin: CGFloat = 56
    /// The column the rows and the groups of a step sit in.
    static let columnWidth: CGFloat = 568

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch flow.step {
                case .welcome: WelcomeIntroStep()
                case .goStraightToIt: WelcomeNumberedStep(step: .goStraightToIt)
                case .seeAFile: WelcomeNumberedStep(step: .seeAFile)
                case .doMore: WelcomeNumberedStep(step: .doMore)
                case .makeItYours: WelcomeSettingsStep()
                }
            }
            .id(flow.step)
            .transition(reduceMotion ? .identity : .opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            WelcomeBottomBar()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: flow.step)
        .frame(width: WelcomeWindowController.size.width, height: WelcomeWindowController.size.height)
        .background(.background)
        // under the transparent title bar: the band starts at the window's very top
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("welcome.root")
    }
}

// MARK: - the bar at the bottom

private struct WelcomeBottomBar: View {
    private let flow = WelcomeFlow.shared

    var body: some View {
        HStack(spacing: 0) {
            HStack {
                if !flow.step.isLast {
                    Button("Skip") { flow.skip() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("welcome.skip")
                        .accessibilityHint(String(localized: "Closes Welcome. Help ▸ Welcome to Super Explorer brings it back."))
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)

            WelcomeDots(current: flow.step)

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                if !flow.step.isFirst {
                    Button("Back") { flow.back() }
                        .accessibilityIdentifier("welcome.back")
                }
                if flow.step.isLast {
                    Button("Start Exploring") { flow.continueOrStart() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("welcome.start")
                } else {
                    Button("Continue") { flow.continueOrStart() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("welcome.continue")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .padding(.horizontal, WelcomeRootView.margin)
        .frame(height: 72)
    }
}

/// Five small dots: where you are.
private struct WelcomeDots: View {
    let current: WelcomeStep

    var body: some View {
        HStack(spacing: 8) {
            ForEach(WelcomeStep.allCases, id: \.self) { step in
                Circle()
                    .fill(step == current ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Step \(current.number) of \(WelcomeStep.count)"))
        .accessibilityIdentifier("welcome.dots")
    }
}

// MARK: - headings and rows

private struct WelcomeHeading: View {
    let title: String
    var subtitle: String?
    var large = false

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(large ? .largeTitle.bold() : .title.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("welcome.title")
            if let subtitle {
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("welcome.subtitle")
            }
        }
        .frame(maxWidth: 520)
    }
}

/// A shortcut as a key cap.
struct WelcomeKeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(.subheadline, design: .rounded).weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator, lineWidth: 0.5))
            .fixedSize()
    }
}

/// A feature row: a symbol or number badge, a bold title, the shortcut as a key cap at the right, and one or two lines of explanation.
private struct WelcomeFeatureRow: View {
    enum Lead {
        case symbol(String)
        case number(Int)
    }

    let lead: Lead
    let title: String
    var shortcut: String?
    let detail: String
    let identifier: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            leading
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                // one height for the title line with and without a key cap, so every row has the same distance between title and text
                HStack(alignment: .center) {
                    Text(title).font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    if let shortcut { WelcomeKeyCap(text: shortcut) }
                }
                .frame(height: 22)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var leading: some View {
        switch lead {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
        case .number(let n):
            WelcomeBadge(number: n, size: 24)
                .accessibilityHidden(true)
        }
    }
}

/// A numbered badge in the accent colour (the same one the drawing uses to point at things).
struct WelcomeBadge: View {
    let number: Int
    var size: CGFloat = 16

    var body: some View {
        Text("\(number)")
            .font(.system(size: size * 0.58, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color.accentColor, in: .circle)
    }
}

// MARK: - step 1

private struct WelcomeIntroStep: View {
    var body: some View {
        VStack(spacing: 0) {
            // the picture IS the app's open folder: no icon of its own under it
            WelcomeBand(name: .hero)
            Spacer(minLength: 8)
            WelcomeHeading(
                title: String(localized: "Welcome to Super Explorer"),
                subtitle: String(localized: "A file explorer that feels like Finder and does more in one window."), large: true)
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 20) {
                WelcomeFeatureRow(
                    lead: .symbol("keyboard"), title: String(localized: "What you know still works"),
                    detail: String(localized: "Finder’s shortcuts, tabs, tags, Quick Look and the Trash work the way you are used to."),
                    identifier: "welcome.promise.1")
                WelcomeFeatureRow(
                    lead: .symbol("rectangle.split.2x2"), title: String(localized: "More in one window"),
                    detail: String(localized: "Previews, up to four folders, a terminal and your apps sit next to your files."),
                    identifier: "welcome.promise.2")
                WelcomeFeatureRow(
                    lead: .symbol("lock.shield"), title: String(localized: "Your files stay on this Mac"),
                    detail: String(localized: "There is no account. Super Explorer goes online only to look for updates."),
                    identifier: "welcome.promise.3")
            }
            .frame(width: 500)
            Spacer(minLength: 8)
        }
    }
}

// MARK: - steps 2 to 4

private struct WelcomeNumberedStep: View {
    let step: WelcomeStep

    private var artwork: WelcomeArtwork.Name {
        switch step {
        case .goStraightToIt: .find
        case .seeAFile: .look
        default: .work
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // the picture is only the backdrop; the numbered drawing of this window sits on it, in the calm middle
            ZStack {
                WelcomeBand(name: artwork)
                WelcomePicture(step: step)
                    .padding(.bottom, 26)
            }
            .frame(height: WelcomeBand.height)
            // fixed gaps, top-anchored: the title and the first row are at the same place on steps 2, 3 and 4, only the text changes
            WelcomeHeading(title: title)
                .padding(.top, 12)
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    WelcomeFeatureRow(
                        lead: .number(index + 1), title: row.title, shortcut: row.shortcut, detail: row.detail,
                        identifier: "welcome.row.\(index + 1)")
                }
            }
            .frame(width: 500)
            .padding(.top, 16)
        }
    }

    private var title: String {
        switch step {
        case .goStraightToIt: String(localized: "Go straight to it")
        case .seeAFile: String(localized: "See a file before you open it")
        default: String(localized: "Do more at once")
        }
    }

    private var rows: [(title: String, shortcut: String?, detail: String)] {
        switch step {
        case .goStraightToIt:
            [
                (
                    String(localized: "Address bar"), WelcomeShortcuts.addressBar,
                    String(localized: "Click its empty part and type or paste a path. Each folder name in it is a button.")
                ),
                (
                    String(localized: "Search"), WelcomeShortcuts.search,
                    String(localized: "Looks in the folder you are in and everything below it. It can read inside files too.")
                ),
                (
                    String(localized: "Command palette"), WelcomeShortcuts.palette,
                    String(localized: "Type a few letters to run any command or go back to a recent folder.")
                ),
            ]
        case .seeAFile:
            [
                (
                    String(localized: "Preview"), WelcomeShortcuts.preview,
                    String(localized: "The pane on the right shows pictures, PDFs, code, spreadsheets, videos and what is inside a ZIP.")
                ),
                (
                    String(localized: "Quick Look"), WelcomeShortcuts.quickLook,
                    String(localized: "Select a file and press Space to see it large. The arrow keys go to the next one.")
                ),
                (
                    String(localized: "Four views"), WelcomeShortcuts.views,
                    String(localized: "Icons, list, columns and gallery. Each folder remembers the one you chose.")
                ),
            ]
        default:
            [
                (
                    String(localized: "Panes"), WelcomeShortcuts.panes,
                    String(localized: "Show up to four folders side by side and drag files from one to the other.")
                ),
                (
                    String(localized: "Drop Stack"), nil,
                    String(localized: "Drop files from different folders on this card, then move or copy them all together.")
                ),
                (
                    String(localized: "Open here"), WelcomeShortcuts.openHere,
                    String(localized: "Open the folder you are in with Terminal, Xcode or any app you add to this bar.")
                ),
            ]
        }
    }
}
