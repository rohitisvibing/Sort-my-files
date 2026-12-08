import SortCore
import SwiftUI

struct PrivacyPane: View {
    @Environment(AppState.self) private var app
    @State private var confirmClear = false
    @State private var extensionsText = ""

    var body: some View {
        let profile = app.binding(for: app.activeProfileID)
        let p = profile.wrappedValue
        Form {
            ProfileBar()

            Section {
                Toggle("Send file contents to Gemini", isOn: profile.privacy.sendContents)
                    .disabled(p.privacy.metadataOnly)
                Toggle("Upload whole files when needed", isOn: profile.privacy.allowFileUploads)
                    .disabled(!p.privacy.sendContents || p.privacy.metadataOnly)
                Toggle("Names and dates only", isOn: profile.privacy.metadataOnly)
            } header: {
                Text("What Gemini sees")
            } footer: {
                Text(explanation(p.privacy))
            }

            Section {
                Toggle("Always review sensitive documents", isOn: profile.privacy.reviewSensitiveFiles)
            } footer: {
                Text("Passports, tax forms, bank statements and medical records are spotted on your Mac, then held for your review.")
            }

            Section {
                ForEach(p.privacy.excludedFolders, id: \.self) { path in
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(abbreviate(path)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { profile.wrappedValue.privacy.excludedFolders.removeAll { $0 == path } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Stop excluding \(path)")
                    }
                }
                Button("Add Folder…") {
                    if let url = app.chooseFolder(prompt: "Exclude", message: "Sort will skip files in this folder.") {
                        profile.wrappedValue.privacy.excludedFolders.append(url.path)
                    }
                }
                LabeledContent("File types") {
                    TextField("", text: $extensionsText, prompt: Text("e.g. key, pem, kdbx"))
                        .onSubmit { saveExtensions(profile) }
                        .frame(maxWidth: 240)
                }
            } header: {
                Text("Never touch")
            } footer: {
                Text("Excluded files are listed in review but never read, sent or moved.")
            }

            Section {
                Button("Clear Activity History…", role: .destructive) { confirmClear = true }
            } footer: {
                Text("History powers Undo. Clearing it doesn't change any files, but past batches can no longer be undone.")
            }
        }
        .onAppear { extensionsText = p.privacy.excludedExtensions.joined(separator: ", ") }
        .onChange(of: app.activeProfileID) { extensionsText = app.activeProfile.privacy.excludedExtensions.joined(separator: ", ") }
        .onDisappear { saveExtensions(profile) }
        .confirmationDialog("Clear all activity history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) {
                try? app.env.ledger.clearHistory()
                try? app.env.corrections.clear()
                app.historyRevision += 1
            }
        } message: {
            Text("Your files stay where they are.")
        }
    }

    private func saveExtensions(_ profile: Binding<ClassificationProfile>) {
        let list = extensionsText.split(whereSeparator: { $0 == "," || $0 == " " })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() }
            .filter { !$0.isEmpty }
        if list != profile.wrappedValue.privacy.excludedExtensions {
            profile.wrappedValue.privacy.excludedExtensions = list
        }
    }

    private func explanation(_ privacy: PrivacyPolicy) -> String {
        if privacy.metadataOnly {
            return "Only file names, types, sizes and dates are sent to Google. Classification is less accurate, and more files will need review."
        }
        if privacy.sendContents {
            var s = "Short text excerpts and small previews are sent to Google with names and dates. Text is read on your Mac first, so whole documents aren't sent."
            if privacy.allowFileUploads {
                s += " Audio, video and scanned PDFs may be uploaded whole; Sort deletes them from Google right after, and Google removes any leftovers within 48 hours."
            }
            return s + " How Google handles this data depends on your Google account and API plan."
        }
        return "Contents stay on your Mac. Gemini only sees names, types, sizes and dates until you allow contents."
    }
}
