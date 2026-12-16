import SuperExplorerCore
import SwiftUI

/// The checklist popover (ON2): "Getting Started", "2 of 6 done", six lines and a footer. About 340 pt wide.
struct GettingStartedListView: View {
    var show: (GettingStartedItem) -> Void
    var hide: () -> Void
    var finish: () -> Void
    var close: () -> Void

    var body: some View {
        let state = WelcomeStore.shared.checklist
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Getting Started")
                    .font(.headline)
                    .accessibilityIdentifier("gettingstarted.title")
                Text(state.progressText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("gettingstarted.progress")
            }
            .padding(.bottom, 12)

            VStack(alignment: .leading, spacing: 2) {
                ForEach(GettingStartedItem.allCases, id: \.self) { item in
                    GettingStartedLine(item: item, done: state.isDone(item), showMe: { show(item) })
                }
            }

            Divider().padding(.vertical, 12)

            if state.isAllDone {
                // a small picture for the end of the list
                WelcomeArtworkImage(name: .done)
                    .frame(width: 300, height: 120)
                    .clipShape(.rect(cornerRadius: 12))
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 12)
                HStack {
                    Text(GettingStartedWords.allDone)
                        .font(.callout.weight(.medium))
                        .accessibilityIdentifier("gettingstarted.all-done")
                    Spacer(minLength: 8)
                    Button("Done", action: finish)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("gettingstarted.done")
                }
            } else {
                Button("Hide Getting Started", action: hide)
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("gettingstarted.hide")
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .onExitCommand(perform: close)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gettingstarted.list")
    }
}

/// One line: an empty circle and a "Show Me" button while it is open, a filled check in the accent colour and a quiet title once it is done.
private struct GettingStartedLine: View {
    let item: GettingStartedItem
    let done: Bool
    var showMe: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 17))
                .foregroundStyle(done ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                .accessibilityLabel(done ? String(localized: "Done") : String(localized: "Not done"))
                .accessibilityIdentifier("gettingstarted.mark.\(item.rawValue)")
            VStack(alignment: .leading, spacing: 3) {
                Text(GettingStartedWords.title(item))
                    .font(.callout)
                    .foregroundStyle(done ? .secondary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let key = GettingStartedWords.shortcut(item), !done { WelcomeKeyCap(text: key) }
            }
            Spacer(minLength: 8)
            if !done {
                Button("Show Me", action: showMe)
                    .controlSize(.small)
                    .accessibilityIdentifier("gettingstarted.showme.\(item.rawValue)")
            }
        }
        .frame(height: 46)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(GettingStartedWords.title(item))
        .accessibilityIdentifier("gettingstarted.row.\(item.rawValue)")
    }
}

/// A tip: what the control is, one sentence, and "Got It".
struct GettingStartedTipView: View {
    let item: GettingStartedItem
    var gotIt: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(GettingStartedWords.tipTitle(item))
                .font(.headline)
                .accessibilityIdentifier("gettingstarted.tip.title")
            Text(GettingStartedWords.tipText(item))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("gettingstarted.tip.text")
            HStack {
                Spacer()
                Button("Got It", action: gotIt)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("gettingstarted.tip.gotit")
            }
            .padding(.top, 4)
        }
        .padding(14)
        .frame(width: 260, alignment: .leading)
        .onExitCommand(perform: gotIt)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gettingstarted.tip")
    }
}
