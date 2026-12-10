import SortCore
import SwiftUI

struct ClassificationPane: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let profile = app.binding(for: app.activeProfileID)
        let p = profile.wrappedValue
        Form {
            ProfileBar()

            Section {
                Picker("Organize", selection: profile.mode) {
                    ForEach(ClassificationMode.allCases) { Text($0.title).tag($0) }
                }
                Text(p.mode.explanation).font(.callout).foregroundStyle(.secondary)
            }

            if p.mode == .date {
                Section("Dates") {
                    Picker("Folders", selection: profile.dateGranularity) {
                        ForEach(DateGranularity.allCases) { Text($0.title).tag($0) }
                    }
                    if p.dateGranularity == .financialYear { FinancialYearPicker(month: profile.financialYearStartMonth) }
                    if p.dateGranularity == .custom {
                        TextField("Pattern", text: profile.customDatePattern, prompt: Text("yyyy/MM MMMM"))
                        Text("Use “/” between folder levels. yyyy = year, MM = month number, MMMM = month name, Q = quarter.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Use", selection: profile.dateSource) {
                        ForEach(DateSource.allCases) { Text($0.title).tag($0) }
                    }
                }
            }

            if p.mode == .combined {
                Section {
                    HierarchyEditor(levels: profile.hierarchy)
                    if p.hierarchy.contains(.financialYear) || p.hierarchy.contains(.year) || p.hierarchy.contains(.yearMonth) {
                        Picker("Dates from", selection: profile.dateSource) {
                            ForEach(DateSource.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    if p.hierarchy.contains(.financialYear) { FinancialYearPicker(month: profile.financialYearStartMonth) }
                } header: {
                    Text("Folder levels")
                } footer: {
                    Text("Drag to reorder. Sort fills in dates and file types itself; Gemini picks the category and subcategory from your list.")
                }
            }

            if p.mode.usesAI {
                Section {
                    TextEditor(text: profile.instructions)
                        .font(.body)
                        .frame(minHeight: 90)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel("Extra instructions for Gemini")
                } header: {
                    Text("Extra instructions")
                } footer: {
                    Text("Sent with every file. For example: “Bank statements go in Finance › Taxes. Anything from Acme Corp is Work › Documents.”")
                }
            }

            if p.mode.usesAI {
                Section {
                    CategoryTreeEditor(nodes: profile.categories)
                    TextField("When nothing fits, use", text: profile.fallbackCategory)
                } header: {
                    Text("Categories")
                } footer: {
                    Text("Describe each folder: Gemini decides from these descriptions, and files only ever go to folders in this list. Removing a category here never touches folders or files.")
                }
            }

            if p.mode.usesAI {
                Section {
                    LabeledContent("Ask me when Sort is less than") {
                        HStack {
                            Slider(value: profile.confidenceThreshold, in: 0.5...0.95, step: 0.05)
                                .frame(width: 160)
                            Text("\(Int(p.confidenceThreshold * 100))% sure").monospacedDigit().frame(width: 72, alignment: .leading)
                        }
                    }
                } footer: {
                    Text("Confidence comes from the Decisions API's probabilities. It's an estimate, not a guarantee.")
                }
            }

            Section("Folders you drop") {
                Picker("Dropped folders", selection: profile.preserveDroppedFolders) {
                    Text("Keep each folder together").tag(true)
                    Text("Organize the files inside").tag(false)
                }
                Text("Code projects, app bundles, websites and design projects are always kept together.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct FinancialYearPicker: View {
    @Binding var month: Int

    var body: some View {
        Picker("Financial year starts in", selection: $month) {
            ForEach(1...12, id: \.self) { m in
                Text(Calendar.current.monthSymbols[m - 1]).tag(m)
            }
        }
    }
}

/// Reorderable list of up to four folder levels.
struct HierarchyEditor: View {
    @Binding var levels: [HierarchyLevel]

    var body: some View {
        List {
            ForEach(Array(levels.enumerated()), id: \.element) { index, level in
                HStack {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(level.title)
                    if level.isDeterministic {
                        Text("by Sort").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        levels.removeAll { $0 == level }
                    } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .disabled(levels.count <= 1)
                        .accessibilityLabel("Remove \(level.title)")
                }
            }
            .onMove { levels.move(fromOffsets: $0, toOffset: $1) }
        }
        .frame(minHeight: CGFloat(max(levels.count, 1)) * 28 + 12)
        Menu("Add Level") {
            ForEach(HierarchyLevel.selectable.filter { !levels.contains($0) }) { level in
                Button(level.title) { levels.append(level) }
            }
        }
        .disabled(levels.count >= 4)
        .fixedSize()
    }
}

/// Editable tree of categories and subcategories.
struct CategoryTreeEditor: View {
    @Binding var nodes: [CategoryNode]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List {
                CategoryRows(nodes: $nodes, depth: 0)
            }
            .frame(minHeight: 200)
            Button {
                nodes.append(CategoryNode(name: "New Category"))
            } label: {
                Label("Add Category", systemImage: "plus")
            }
            .buttonStyle(.borderless)
        }
    }
}

struct CategoryRows: View {
    @Binding var nodes: [CategoryNode]
    let depth: Int

    var body: some View {
        ForEach($nodes) { $node in
            if node.children.isEmpty || depth >= 2 {
                CategoryRow(node: $node, depth: depth) { nodes.removeAll { $0.id == node.id } }
            } else {
                DisclosureGroup {
                    CategoryRows(nodes: $node.children, depth: depth + 1)
                } label: {
                    CategoryRow(node: $node, depth: depth) { nodes.removeAll { $0.id == node.id } }
                }
            }
        }
        .onMove { nodes.move(fromOffsets: $0, toOffset: $1) }
    }
}

struct CategoryRow: View {
    @Binding var node: CategoryNode
    let depth: Int
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Name", text: $node.name).textFieldStyle(.plain).font(.body.weight(depth == 0 ? .medium : .regular))
                TextField("What belongs here", text: $node.description).textFieldStyle(.plain)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if hovering {
                if depth < 2 {
                    Button { node.children.append(CategoryNode(name: "New")) } label: { Image(systemName: "plus.circle") }
                        .buttonStyle(.borderless)
                        .help("Add a subcategory")
                        .accessibilityLabel("Add subcategory to \(node.name)")
                }
                Button(role: .destructive, action: onDelete) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove from your categories")
                    .accessibilityLabel("Remove \(node.name)")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if depth < 2 { Button("Add Subcategory") { node.children.append(CategoryNode(name: "New")) } }
            Button("Remove", role: .destructive, action: onDelete)
        }
    }
}
