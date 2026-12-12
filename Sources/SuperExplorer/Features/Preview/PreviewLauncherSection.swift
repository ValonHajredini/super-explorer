import AppKit
import SuperExplorerCore
import SwiftUI

/// LB1's "Apps for this folder" card under the rows, while the pane describes a folder (the selected one, or the folder you are in):
/// whose launcher set it uses and a link to set apps just for it (Hap's `LauncherPreview`). The words are `PreviewLauncherText`
/// (Core); what the launcher knows is `Launcher.describe(folder:)` — `LauncherStore` is `@Observable`, so a set changed in the sheet
/// shows here at once.
struct PreviewLauncherSection: View {
    let context: WindowContext
    let entry: FileEntry

    var body: some View {
        let description = Launcher.describe(folder: entry.url)
        let summary = PreviewLauncherText.summary(
            isInherited: description.isInherited, sourceName: description.originName, appNames: description.apps.map(\.title))
        VStack(alignment: .leading, spacing: 3) {
            Text(PreviewLauncherText.heading())
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(Self.attributed(summary))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("preview.launcher.summary")
            // a link-looking `Text` with a tap, as "Where" is: the in-process driver can find and click a text
            Text(PreviewLauncherText.setUp(folderName: PathUtil.folderTitle(entry.url)))
                .font(.callout)
                .foregroundStyle(Color(nsColor: .linkColor))
                .lineLimit(2)
                .contentShape(Rectangle())
                .onTapGesture { setUp() }
                .pointerStyle(.link)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { setUp() }
                .accessibilityIdentifier("preview.launcher.setup")
        }
    }

    static func attributed(_ summary: (text: String, bold: String?)) -> AttributedString {
        var text = AttributedString(summary.text)
        if let bold = summary.bold, let range = text.range(of: bold) {
            text[range].font = .callout.weight(.semibold)
            text[range].foregroundColor = .primary
        }
        return text
    }

    /// The sheet for this folder: File ▸ Set Apps for This Folder… when it is the pane's own folder, else the sheet for the selected one.
    private func setUp() {
        let ctx = context.commandContext()
        if entry.url.fileNormalized == ctx.path.fileNormalized {
            CommandDispatcher.shared.run(commandID: Launcher.setupCommandID, in: ctx)
        } else if let window = context.window {
            LauncherSetupSheet.present(folder: entry.url, in: window)
        }
    }
}
