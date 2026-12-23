import SuperExplorerCore
import SwiftUI

/// What the transfers popover shows: one row per transfer that is old enough to be shown — a title ("Copying 3 items to Downloads"), a
/// bar, the line under it ("1.2 GB of 4.8 GB — about 2 min left"), the file being written and a Cancel button.
struct TransferListView: View {
    let center: TransferCenter

    var body: some View {
        let shown = center.visible
        VStack(spacing: 0) {
            ForEach(center.questions, id: \.questionID) { question in
                question.makeCard()
                Divider()
            }
            if shown.isEmpty, !center.questions.isEmpty {
                EmptyView()
            } else if shown.isEmpty {
                Text("No transfers in progress")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .accessibilityIdentifier("transfers.empty")
            } else {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, transfer in
                    if index > 0 { Divider() }
                    TransferRowView(transfer: transfer, index: index)
                }
            }
        }
        .frame(width: 360)
    }
}

/// One transfer. Reads the `@Observable` transfer, so it follows the counters the centre looks at ~8 times a second.
struct TransferRowView: View {
    let transfer: Transfer
    let index: Int

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(transfer.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("transfers.row.\(index).title")
                bar
                Text(transfer.line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("transfers.row.\(index).line")
                if let names = transfer.changedNames {
                    SuperDropNamesLine(report: names, computer: nil, future: false, identifier: "transfers.row.\(index).names")
                }
                if case .noContact = transfer.pause {
                    HStack(spacing: 8) {
                        Button(String(localized: "Try again")) { transfer.onTryAgain?() }
                            .controlSize(.small)
                            .accessibilityIdentifier("transfers.row.\(index).try-again")
                        Button(String(localized: "Remove")) { transfer.onRemove?() }
                            .controlSize(.small)
                            .accessibilityIdentifier("transfers.row.\(index).remove")
                    }
                }
                // the file being written; the line keeps its height while there is none so the row does not jump
                Text(transfer.currentName.isEmpty ? " " : transfer.currentName)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("transfers.row.\(index).current")
            }
            Button {
                transfer.cancel()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(transfer.isCancelling)
            .help(String(localized: "Cancel"))
            .accessibilityLabel(Text("Cancel \(transfer.title)"))
            .accessibilityIdentifier("transfers.row.\(index).cancel")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// A bar that says how far it is; a bar with no total (the pre-walk is still counting, or gave up) is the indeterminate one; a
    /// transfer waiting for its turn has not started: an empty bar.
    @ViewBuilder private var bar: some View {
        if transfer.isWaiting {
            ProgressView(value: 0).progressViewStyle(.linear)
        } else if let fraction = transfer.fraction {
            ProgressView(value: fraction).progressViewStyle(.linear)
                .accessibilityValue(Text("\(Int((fraction * 100).rounded())) percent"))
        } else {
            ProgressView().progressViewStyle(.linear)
        }
    }
}
