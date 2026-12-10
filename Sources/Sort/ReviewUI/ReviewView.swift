import AppKit
import QuickLook
import SortCore
import SwiftUI

struct ReviewView: View {
    @Environment(AppState.self) private var app
    @State private var selection = Set<PlannedItem.ID>()
    @State private var folderFilter: String?
    @State private var attentionOnly = false
    @State private var quickLookURL: URL?

    var body: some View {
        if let plan = app.currentPlan {
            NavigationSplitView {
                FolderTree(plan: plan, selection: $folderFilter)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
            } detail: {
                VStack(spacing: 0) {
                    table(plan)
                    Divider()
                    footer(plan)
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $attentionOnly) {
                        Text("All Files").tag(false)
                        Text("Needs Attention").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle(plan.runnable.count == 1 ? "1 file ready" : "\(plan.runnable.count) files ready")
        } else {
            ContentUnavailableView("Nothing to review", systemImage: "tray",
                                   description: Text("Drop files on the notch to plan a new batch."))
                .frame(minWidth: 480, minHeight: 320)
        }
    }

    private func visibleItems(_ plan: ExecutionPlan) -> [PlannedItem] {
        plan.items.filter { item in
            (!attentionOnly || item.requiresReview || !item.included)
                && (folderFilter.map { item.destinationFolder.path.hasPrefix($0) } ?? true)
        }
    }

    private func table(_ plan: ExecutionPlan) -> some View {
        let items = visibleItems(plan)
        return Table(items, selection: $selection) {
            TableColumn("") { item in
                Toggle("", isOn: Binding(get: { item.included }, set: { v in update(item.id) { $0.included = v } }))
                    .labelsHidden()
                    .disabled(item.status == .blocked)
                    .accessibilityLabel("Include \(item.source.lastPathComponent)")
            }
            .width(24)
            TableColumn("File") { item in
                HStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.source.path)).resizable().frame(width: 16, height: 16)
                    Text(item.source.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    if item.requiresReview {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                            .help(item.issues.filter(\.needsReview).map(\.message).joined(separator: "\n"))
                            .accessibilityLabel("Needs attention")
                    }
                }
                .opacity(item.included ? 1 : 0.5)
            }
            .width(min: 160, ideal: 220)
            TableColumn("New Name") { item in
                CommitField(text: item.finalName, enabled: item.kind == .file && item.included) { new in
                    revise(item, name: new)
                }
            }
            .width(min: 120, ideal: 180)
            TableColumn("Folder") { item in
                CommitField(text: item.relativeFolder, enabled: item.included) { new in
                    revise(item, folder: new)
                }
            }
            .width(min: 140, ideal: 200)
            TableColumn("Match") { item in
                Text(note(for: item))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(([item.proposal.reasoningSummary] + item.issues.map(\.message)).joined(separator: "\n"))
            }
            .width(min: 160, ideal: 260)
        }
        .contextMenu(forSelectionType: PlannedItem.ID.self) { ids in
            Button("Include") { ids.forEach { id in update(id) { $0.included = $0.status != .blocked } } }
            Button("Exclude") { ids.forEach { id in update(id) { $0.included = false } } }
            Divider()
            Button("Quick Look") { quickLookURL = item(ids.first)?.source }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(ids.compactMap { item($0)?.source })
            }
        } primaryAction: { ids in
            quickLookURL = item(ids.first)?.source
        }
        .onKeyPress(.space) {
            guard let first = selection.first, let url = item(first)?.source else { return .ignored }
            quickLookURL = url
            return .handled
        }
        .onDeleteCommand {
            selection.forEach { id in update(id) { $0.included = false } }
        }
        .quickLookPreview($quickLookURL, in: items.map(\.source))
    }

    private func footer(_ plan: ExecutionPlan) -> some View {
        let attention = plan.items.filter { $0.included && $0.requiresReview }.count
        let skipped = plan.items.filter { !$0.included }.count + plan.skipped.count
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(plan.transfer == .move ? "Move" : "Copy") \(plan.runnable.count) of \(plan.items.count) files")
                    .monospacedDigit()
                if attention > 0 || skipped > 0 {
                    Text([attention > 0 ? "\(attention) need attention" : nil, skipped > 0 ? "\(skipped) left as they are" : nil]
                        .compactMap { $0 }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Cancel") { app.discardJob() }
                .keyboardShortcut(.cancelAction)
            Button(plan.transfer == .move ? "Organize" : "Copy Files") { app.organizeCurrentJob() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(plan.runnable.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func note(for item: PlannedItem) -> String {
        if let issue = item.issues.first(where: { !$0.needsReview && $0 != .protectedUnit }) ?? item.issues.first(where: \.needsReview) {
            return issue.message
        }
        return item.proposal.reasoningSummary.isEmpty ? item.proposal.description : item.proposal.reasoningSummary
    }

    private func item(_ id: PlannedItem.ID?) -> PlannedItem? {
        guard let id else { return nil }
        return app.currentPlan?.items.first { $0.id == id }
    }

    private func update(_ id: PlannedItem.ID, _ change: (inout PlannedItem) -> Void) {
        guard var plan = app.currentPlan, let i = plan.items.firstIndex(where: { $0.id == id }) else { return }
        change(&plan.items[i])
        app.updatePlan(plan)
    }

    private func revise(_ item: PlannedItem, folder: String? = nil, name: String? = nil) {
        guard var plan = app.currentPlan, let i = plan.items.firstIndex(where: { $0.id == item.id }) else { return }
        let category = folder.flatMap { $0.split(separator: "/").first.map(String.init) }
        var revised = OrganizationPlanner().revise(item, relativeFolder: folder, category: category, name: name,
                                                   in: plan, profile: app.currentJob?.profile ?? app.activeProfile)
        revised.included = true
        plan.items[i] = revised
        app.updatePlan(plan)
    }
}

/// Text field that only reports a change when editing ends.
private struct CommitField: View {
    let text: String
    let enabled: Bool
    let onCommit: (String) -> Void
    @State private var draft = ""

    var body: some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain)
            .disabled(!enabled)
            .foregroundStyle(enabled ? .primary : .secondary)
            .onAppear { draft = text }
            .onChange(of: text) { draft = text }
            .onSubmit { if draft != text { onCommit(draft) } }
    }
}

private struct FolderTree: View {
    let plan: ExecutionPlan
    @Binding var selection: String?

    var body: some View {
        List(selection: $selection) {
            Section("New layout") {
                OutlineGroup(FolderNode.tree(for: plan.items), children: \.optionalChildren) { node in
                    Label(node.name, systemImage: "folder")
                        .badge(node.fileCount)
                        .tag(Optional(node.path))
                }
            }
            if !plan.skipped.isEmpty {
                Section("Not included") {
                    ForEach(plan.skipped, id: \.self) { s in
                        VStack(alignment: .leading) {
                            Text((s.path as NSString).lastPathComponent).lineLimit(1)
                            Text(s.reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}
