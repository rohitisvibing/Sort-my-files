import SortCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            List(SettingsPane.allCases, selection: $app.settingsPane.optional) { pane in
                Label(pane.title, systemImage: pane.symbol).tag(pane)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            Group {
                switch app.settingsPane {
                case .general: GeneralPane()
                case .classification: ClassificationPane()
                case .destinations: DestinationsPane()
                case .ai: AIPane()
                case .privacy: PrivacyPane()
                case .about: AboutPane()
                }
            }
            .formStyle(.grouped)
            .navigationTitle(app.settingsPane.title)
        }
    }
}

extension Binding where Value == SettingsPane {
    /// List selection wants an optional.
    var optional: Binding<SettingsPane?> {
        Binding<SettingsPane?>(get: { wrappedValue }, set: { if let v = $0 { wrappedValue = v } })
    }
}

/// Profile chooser shown at the top of profile-specific panes.
struct ProfileBar: View {
    @Environment(AppState.self) private var app
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    var body: some View {
        @Bindable var app = app
        Section {
            HStack {
                Picker("Profile", selection: $app.activeProfileID) {
                    ForEach(app.profiles) { p in
                        Text(p.id == app.defaultProfileID ? "\(p.name) (default)" : p.name).tag(p.id)
                    }
                }
                Menu {
                    Button("New Profile") { create(from: nil) }
                    Button("Duplicate “\(app.activeProfile.name)”") { create(from: app.activeProfile) }
                    Button("Rename…") { newName = app.activeProfile.name; renaming = true }
                    Divider()
                    Button("Use as Default") {
                        try? app.env.profiles.setDefault(app.activeProfileID)
                        app.reloadProfiles()
                    }
                    .disabled(app.activeProfileID == app.defaultProfileID)
                    Divider()
                    Button("Delete Profile…", role: .destructive) { confirmDelete = true }
                        .disabled(app.profiles.count < 2)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Profile actions")
            }
        } footer: {
            Text("Each profile keeps its own classification, destinations and privacy choices. Switch profiles from the notch or the menu bar.")
        }
        .alert("Rename Profile", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") {
                var p = app.activeProfile
                let trimmed = newName.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { p.name = trimmed; app.save(p) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(app.activeProfile.name)”?", isPresented: $confirmDelete) {
            Button("Delete Profile", role: .destructive) {
                try? app.env.profiles.delete(app.activeProfileID)
                app.reloadProfiles()
            }
        } message: {
            Text("Your files and folders aren't affected.")
        }
    }

    private func create(from source: ClassificationProfile?) {
        var p = source ?? ClassificationProfile(name: "New Profile")
        p.id = UUID()
        p.name = source.map { "\($0.name) Copy" } ?? "New Profile"
        app.save(p)
        app.activeProfileID = p.id
    }
}

// MARK: - General

struct GeneralPane: View {
    @Environment(AppState.self) private var app
    @State private var launchAtLogin = LaunchAtLogin.isEnabled

    var body: some View {
        @Bindable var app = app
        let profile = app.binding(for: app.activeProfileID)
        Form {
            Section {
                Toggle("Open Sort when you log in", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, new in LaunchAtLogin.set(new) }
                    .disabled(!LaunchAtLogin.isAvailable)
                Toggle("Show the drop zone in the notch", isOn: $app.settings.notchEnabled)
                Toggle("Show Sort in the menu bar", isOn: $app.settings.menuBarIconEnabled)
                    .disabled(!app.settings.notchEnabled)
            } footer: {
                if !app.settings.notchEnabled {
                    Text("The menu bar icon stays on while the notch is off, so you can always reach Sort.")
                }
            }

            Section {
                Picker("Default profile", selection: Binding(
                    get: { app.defaultProfileID ?? app.activeProfileID },
                    set: { try? app.env.profiles.setDefault($0); app.reloadProfiles() })) {
                    ForEach(app.profiles) { Text($0.name).tag($0.id) }
                }
                Picker("Before organizing", selection: profile.reviewPolicy) {
                    ForEach(ReviewPolicy.allCases) { Text($0.title).tag($0) }
                }
                Picker("Files are", selection: profile.destination.transfer) {
                    Text("Moved").tag(TransferMode.move)
                    Text("Copied").tag(TransferMode.copy)
                }
            } header: {
                Text("Organizing")
            } footer: {
                Text("These apply to “\(app.activeProfile.name)”. Sort always asks first when something needs your judgement, like name conflicts or sensitive files.")
            }

            Section("Notifications") {
                Toggle("Notify me when a long batch finishes", isOn: $app.settings.notifyOnCompletion)
            }
        }
    }
}

// MARK: - About

struct AboutPane: View {
    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sort").font(.title2.weight(.semibold))
                        Text("Version \(AppInfo.version) (\(AppInfo.build))").foregroundStyle(.secondary)
                        Text("Open source under the MIT License").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                if let repo = AppInfo.repositoryURL, let url = URL(string: repo) {
                    Link("Source code on GitHub", destination: url)
                    Link("Report an issue", destination: url.appendingPathComponent("issues/new/choose"))
                    Link("Contributing guide", destination: url.appendingPathComponent("blob/main/CONTRIBUTING.md"))
                    Link("Check for updates", destination: url.appendingPathComponent("releases/latest"))
                } else {
                    LabeledContent("Source code", value: "Built from a local checkout")
                    Text("This build doesn't point to a published repository, so update checks and issue links are off.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Your data") {
                Text("Sort has no account, no server and no telemetry. Settings, history and caches stay in ~/Library/Application Support/Sort. Your Gemini API key stays in your Keychain.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
