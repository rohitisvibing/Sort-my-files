import AppKit
import SortCore
import SwiftUI

struct ActivityView: View {
    @Environment(AppState.self) private var app
    @State private var search = ""
    @State private var batches: [LedgerBatch] = []
    @State private var selection = Set<Int64>()
    @State private var problem: UndoProblem?

    struct UndoProblem: Identifiable {
        let id = UUID()
        let batchID: String
        let operations: [LedgerOperation]?
        let messages: [String]
    }

    var body: some View {
        Group {
            if batches.isEmpty {
                ContentUnavailableView(search.isEmpty ? "No activity yet" : "No results",
                                       systemImage: search.isEmpty ? "clock" : "magnifyingglass",
                                       description: Text(search.isEmpty ? "Files you organize appear here, ready to undo." : "Try a file name, folder or category."))
            } else {
                List(selection: $selection) {
                    ForEach(batches) { batch in
                        Section {
                            ForEach(batch.fileOperations) { op in
                                OperationRow(op: op, root: batch.destination)
                                    .tag(op.id)
                                    .contextMenu {
                                        Button("Show in Finder") { reveal(op) }
                                        Button("Undo") { undo([op]) }.disabled(op.state != .done)
                                    }
                            }
                        } header: {
                            BatchHeader(batch: batch) { undoBatch(batch.id) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search files, folders, categories")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    undoSelectionOrLatest()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .keyboardShortcut("z", modifiers: .command)
                .help("Undo the selected files, or the most recent batch")
            }
        }
        .navigationTitle("Activity")
        .task(id: search) { reload() }
        .onChange(of: app.historyRevision) { reload() }
        .alert(item: $problem) { p in
            Alert(title: Text("Some files weren't put back"),
                  message: Text(p.messages.prefix(4).joined(separator: "\n") + "\n\nPut them back anyway? Changed files keep their changes, and a file in the way is kept with a new name."),
                  primaryButton: .default(Text("Put Back Anyway")) { forceUndo(p) },
                  secondaryButton: .cancel(Text("Leave Them")))
        }
    }

    private func reload() {
        batches = (try? app.env.ledger.batches(search: search)) ?? []
    }

    private func reveal(_ op: LedgerOperation) {
        let url = op.state == .undone ? (op.source ?? op.destination) : op.destination
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func undoBatch(_ id: String) {
        guard let outcome = app.undo(batchID: id) else { return }
        reload()
        if !outcome.problems.isEmpty {
            problem = UndoProblem(batchID: id, operations: nil, messages: outcome.problems.map(\.error.userMessage))
        }
    }

    private func undo(_ ops: [LedgerOperation], options: Undoer.Options = Undoer.Options()) {
        var messages: [String] = []
        var failed: [LedgerOperation] = []
        let undoer = Undoer(ledger: app.env.ledger)
        for op in ops.sorted(by: { $0.seq > $1.seq }) where op.state == .done {
            do { try undoer.undoOperation(op, options: options) } catch let e as SortError {
                messages.append("\(op.destination.lastPathComponent): \(e.userMessage)")
                failed.append(op)
            } catch {}
        }
        // Tidy folders Sort created that are now empty.
        for batchID in Set(ops.map(\.batchID)) {
            for dir in ((try? app.env.ledger.operations(batchID: batchID)) ?? []).reversed() where dir.kind == .mkdir && dir.state == .done {
                try? undoer.undoOperation(dir)
            }
        }
        app.historyRevision += 1
        reload()
        if !failed.isEmpty && !options.allowModified {
            problem = UndoProblem(batchID: failed[0].batchID, operations: failed, messages: messages)
        }
    }

    private func forceUndo(_ p: UndoProblem) {
        let options = Undoer.Options(allowModified: true, restoreWithSuffixIfOccupied: true)
        if let ops = p.operations { undo(ops, options: options) } else { app.undo(batchID: p.batchID, options: options) }
        reload()
    }

    private func undoSelectionOrLatest() {
        let ops = batches.flatMap(\.operations).filter { selection.contains($0.id) }
        if !ops.isEmpty {
            undo(ops)
        } else if let latest = batches.first(where: \.canUndo) {
            undoBatch(latest.id)
        }
    }
}

private struct BatchHeader: View {
    let batch: LedgerBatch
    let onUndo: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if batch.canUndo {
                Button("Undo Batch", action: onUndo).controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private var title: String {
        let n = batch.fileOperations.count
        let verb = batch.mode == .copy ? "copied" : "organized"
        switch batch.state {
        case .undone: return "\(n) \(n == 1 ? "file" : "files") put back"
        default: return "\(n) \(n == 1 ? "file" : "files") \(verb)"
        }
    }

    private var subtitle: String {
        var parts = [batch.createdAt.formatted(date: .abbreviated, time: .shortened)]
        if let d = batch.destination, !d.isEmpty { parts.append(abbreviate(d)) }
        if batch.state == .partiallyFailed { parts.append("some failed") }
        if batch.state == .partiallyUndone { parts.append("partly undone") }
        return parts.joined(separator: " — ")
    }
}

private struct OperationRow: View {
    let op: LedgerOperation
    /// The batch's destination; folders inside it are shown relative to it.
    var root: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 16)
                .accessibilityLabel(stateLabel)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(op.originalName ?? op.destination.lastPathComponent).lineLimit(1)
                    if let new = op.newName, new != op.originalName {
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                        Text(new).lineLimit(1)
                    }
                }
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(op.createdAt.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        if let error = op.error, op.state != .done { return error }
        if op.state == .undone { return "Back in \(abbreviate(op.source?.deletingLastPathComponent().path ?? ""))" }
        let folder = op.destination.deletingLastPathComponent().path
        if let root, !root.isEmpty, folder.hasPrefix(root + "/") {
            return "In " + folder.dropFirst(root.count + 1).split(separator: "/").joined(separator: " › ")
        }
        return abbreviate(folder)
    }

    private var symbol: String {
        switch op.state {
        case .done: op.kind == .copy ? "doc.on.doc" : "checkmark.circle"
        case .undone: "arrow.uturn.backward.circle"
        case .failed: "exclamationmark.triangle"
        case .pending: "clock"
        }
    }

    private var tint: Color {
        switch op.state {
        case .done: .green
        case .undone: .secondary
        case .failed: .red
        case .pending: .orange
        }
    }

    private var stateLabel: String {
        switch op.state {
        case .done: "Organized"
        case .undone: "Undone"
        case .failed: "Failed"
        case .pending: "Interrupted"
        }
    }
}
