import SortCore
import SwiftUI

struct DestinationsPane: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let profile = app.binding(for: app.activeProfileID)
        let p = profile.wrappedValue
        Form {
            ProfileBar()

            Section {
                Picker("Put organized files in", selection: profile.destination.kind) {
                    ForEach(DestinationKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                if p.destination.kind == .localFolder {
                    LabeledContent("Folder") {
                        HStack {
                            Text(p.destination.rootDisplayPath.map(abbreviate) ?? "None chosen")
                                .foregroundStyle(p.destination.rootDisplayPath == nil ? .secondary : .primary)
                                .lineLimit(1).truncationMode(.middle)
                            Button("Choose…") { chooseRoot(profile) }
                        }
                    }
                }
                if p.destination.kind == .inPlace {
                    Text("New folders are made next to the files you drop.").font(.callout).foregroundStyle(.secondary)
                }
            }

            Section {
                Picker("Files are", selection: profile.destination.transfer) {
                    Text("Moved").tag(TransferMode.move)
                    Text("Copied, originals stay put").tag(TransferMode.copy)
                }
            }

            if !p.categories.isEmpty {
                Section {
                    ForEach(p.categories) { node in
                        LabeledContent(node.name) {
                            HStack {
                                Text(node.destinationDisplayPath.map(abbreviate) ?? "Default")
                                    .foregroundStyle(node.destinationDisplayPath == nil ? .secondary : .primary)
                                    .lineLimit(1).truncationMode(.middle)
                                if node.destinationBookmark != nil {
                                    Button("Reset") { setCategory(profile, node.id, url: nil) }
                                }
                                Button("Choose…") {
                                    if let url = app.chooseFolder(prompt: "Use Folder", message: "Where should \(node.name) files go?") {
                                        setCategory(profile, node.id, url: url)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("Per category")
                } footer: {
                    Text("For example, keep Finance in Documents and Screenshots in Pictures.")
                }
            }

            Section("Google Drive") {
                Text("Uploading to Google Drive comes in the next version. Sort will use your own Google Cloud OAuth client, so nothing passes through anyone else's servers.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func chooseRoot(_ profile: Binding<ClassificationProfile>) {
        guard let url = app.chooseFolder(prompt: "Use Folder", message: "Choose where Sort puts organized files.") else { return }
        profile.wrappedValue.destination.rootBookmark = Bookmarks.makeOrPlain(for: url)
        profile.wrappedValue.destination.rootDisplayPath = url.path
    }

    private func setCategory(_ profile: Binding<ClassificationProfile>, _ id: UUID, url: URL?) {
        guard let i = profile.wrappedValue.categories.firstIndex(where: { $0.id == id }) else { return }
        profile.wrappedValue.categories[i].destinationBookmark = url.flatMap(Bookmarks.makeOrPlain)
        profile.wrappedValue.categories[i].destinationDisplayPath = url?.path
    }
}

func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}
