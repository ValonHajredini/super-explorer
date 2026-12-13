import AppKit
import SuperExplorerCore
import SwiftUI

/// "Rename N Items": Finder's three modes (Replace Text, Add Text, Format) over a live list of the new names. A standard sheet on
/// the window; Return renames, Esc cancels, and Rename stays dimmed while a name is taken or twice used.
struct BatchRenameSheet: View {
    @Bindable var model: BatchRenameModel
    let cancel: () -> Void
    private enum Field: Hashable { case find, addText, customName }
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title)
                .font(.headline)
                .accessibilityIdentifier("rename.title")
            Form {
                popUp(
                    String(localized: "Mode"), identifier: "rename.mode", selection: $model.settings.mode,
                    options: [
                        (.replace, String(localized: "Replace Text")), (.add, String(localized: "Add Text")),
                        (.format, String(localized: "Format")),
                    ])
                fields
            }
            // Return in a field renames, as the default button does
            .onSubmit { model.rename() }
            previewList
            VStack(alignment: .leading, spacing: 6) {
                Text(model.note)
                    .font(.subheadline)
                    .foregroundStyle(model.summary.conflicts > 0 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .accessibilityIdentifier("rename.note")
                if let failure = model.failure {
                    Text(failure)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("rename.failure")
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    // the rename cannot be stopped half-way, and closing now would lose what it says if it fails
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("rename.cancel")
                Button("Rename") { model.rename() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canRename)
                    .accessibilityIdentifier("rename.apply")
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { focusFirstField() }
        .onChange(of: model.settings.mode) { focusFirstField() }
    }

    @ViewBuilder private var fields: some View {
        switch model.settings.mode {
        case .replace:
            TextField("Find", text: $model.settings.find)
                .focused($focus, equals: .find)
                .accessibilityIdentifier("rename.find")
            TextField("Replace with", text: $model.settings.replaceWith)
                .accessibilityIdentifier("rename.replace-with")
        case .add:
            TextField("Add text", text: $model.settings.addText)
                .focused($focus, equals: .addText)
                .accessibilityIdentifier("rename.add-text")
            positionPicker($model.settings.addPosition)
        case .format:
            popUp(
                String(localized: "Name format"), identifier: "rename.format", selection: $model.settings.format,
                options: [
                    (.index, String(localized: "Name and Index")), (.counter, String(localized: "Name and Counter")),
                    (.date, String(localized: "Name and Date")),
                ])
            TextField("Custom format", text: $model.settings.customName)
                .focused($focus, equals: .customName)
                .accessibilityIdentifier("rename.custom-name")
            TextField("Start numbers at", text: $model.settings.start)
                .disabled(model.settings.format == .date)
                .accessibilityIdentifier("rename.start")
            positionPicker($model.settings.formatPosition)
        }
    }

    private func positionPicker(_ selection: Binding<BatchRename.Position>) -> some View {
        popUp(
            String(localized: "Where"), identifier: "rename.where", selection: selection,
            options: [(.after, String(localized: "After name")), (.before, String(localized: "Before name"))])
    }

    private func popUp<Value: Equatable>(_ label: String, identifier: String, selection: Binding<Value>, options: [(Value, String)]) -> some View {
        LabeledContent(label) {
            PopUpChoice(label: label, identifier: identifier, selection: selection, options: options)
                .fixedSize()
        }
    }

    private var previewList: some View {
        List(model.previews) { preview in
            HStack(spacing: 6) {
                Text(preview.oldName)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.right")
                    .foregroundStyle(.tertiary)
                    .imageScale(.small)
                Text(preview.newName)
                    .foregroundStyle(preview.problem != nil ? AnyShapeStyle(.red) : AnyShapeStyle(preview.changed ? .primary : .secondary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // its place is kept on every row, so the arrows stay in one column
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .opacity(preview.problem == nil ? 0 : 1)
            }
            .help(preview.problem?.message ?? "")
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("rename.row:\(preview.oldName)")
            .accessibilityLabel(rowLabel(preview))
        }
        .listStyle(.bordered)
        .alternatingRowBackgrounds()
        .frame(height: 200)
        .accessibilityIdentifier("rename.preview")
    }

    private func rowLabel(_ preview: BatchRename.Preview) -> String {
        let names = String(localized: "\(preview.oldName) becomes \(preview.newName)")
        guard let problem = preview.problem else { return names }
        return "\(names). \(problem.message)"
    }

    private func focusFirstField() {
        let field: Field =
            switch model.settings.mode {
            case .replace: .find
            case .add: .addText
            case .format: .customName
            }
        // the field of a mode just chosen exists on the next turn
        DispatchQueue.main.async { focus = field }
    }
}

/// The system pop-up button itself: its lines are in the accessibility tree while it is open, which SwiftUI's `Picker` does not do.
private struct PopUpChoice<Value: Equatable>: NSViewRepresentable {
    let label: String
    let identifier: String
    @Binding var selection: Value
    let options: [(Value, String)]

    final class Coordinator: NSObject {
        var chosen: (Int) -> Void = { _ in }
        @objc func choose(_ sender: NSPopUpButton) { chosen(sender.indexOfSelectedItem) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.addItems(withTitles: options.map(\.1))
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        // the cell is the element VoiceOver (and the test driver) sees
        button.cell?.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityLabel(label)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.chosen = { index in
            if options.indices.contains(index) { selection = options[index].0 }
        }
        if let index = options.firstIndex(where: { $0.0 == selection }), button.indexOfSelectedItem != index { button.selectItem(at: index) }
    }
}

/// Presents the sheet and keeps the one that is up (for the test driver).
@MainActor
enum BatchRenamePresenter {
    private(set) static weak var model: BatchRenameModel?

    static func present(_ ctx: CommandContext) {
        guard let window = ctx.window.window, window.attachedSheet == nil, let presenter = window.contentViewController else { return }
        guard BatchRename.canRenameTogether(ctx.selection.map(\.url)) else {
            FileOpAlerts.shared.show(
                title: String(localized: "These items can’t be renamed together."),
                detail: String(localized: "A folder can’t be renamed together with an item inside it."), on: window)
            return
        }
        let model = BatchRenameModel(context: ctx)
        let sheet = NSHostingController(rootView: BatchRenameSheet(model: model, cancel: {}))
        let close: () -> Void = { [weak sheet, weak presenter] in
            guard let sheet, let presenter, presenter.presentedViewControllers?.contains(sheet) == true else { return }
            presenter.dismiss(sheet)
        }
        sheet.rootView = BatchRenameSheet(model: model, cancel: close)
        sheet.sizingOptions = .preferredContentSize
        model.onFinish = close
        self.model = model
        presenter.presentAsSheet(sheet)
    }
}
