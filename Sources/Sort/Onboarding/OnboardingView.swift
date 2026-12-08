import SortCore
import SwiftUI

/// Three short steps, then a one-time demonstration of the notch.
struct OnboardingView: View {
    @Environment(AppState.self) private var app
    @State private var step = 0
    @State private var keyInput = ""

    private let steps = ["Connect Gemini", "Choose a destination", "Choose how to sort"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to Sort").font(.largeTitle.weight(.semibold))
                Text("Drop your files. Let AI organize them.").font(.title3).foregroundStyle(.secondary)
            }
            .padding(.bottom, 22)

            StepIndicator(steps: steps, current: step)
                .padding(.bottom, 18)

            Group {
                switch step {
                case 0: geminiStep
                case 1: destinationStep
                default: classificationStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                if step > 0 { Button("Back") { step -= 1 } }
                Spacer()
                if step == 0 && !app.hasAPIKey {
                    Button("Set Up Later") { step += 1 }
                }
                Button(step == 2 ? "Start Sorting" : "Continue") { advance() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canContinue)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 40)
        .padding(.bottom, 24)
        .frame(width: 520, height: 560)
    }

    // MARK: Steps

    private var geminiStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sort uses your own Google Gemini API key to understand files. There's no Sort account, and usage is billed by Google to you.")
                .fixedSize(horizontal: false, vertical: true)
            if app.hasAPIKey {
                ConnectionRow(status: app.connection)
            } else {
                SecureField("Gemini API key", text: $keyInput, prompt: Text("Paste your API key"))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .onSubmit(connect)
                HStack {
                    Link("Get a free API key from Google AI Studio", destination: URL(string: "https://aistudio.google.com/apikey")!)
                    Spacer()
                    Button("Connect", action: connect)
                        .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty || app.connection == .testing)
                }
                if app.connection != .unknown { ConnectionRow(status: app.connection) }
            }
            Text("The key is stored in your Mac's Keychain and only ever sent to Google.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var destinationStep: some View {
        let profile = app.binding(for: app.activeProfileID)
        let p = profile.wrappedValue
        return VStack(alignment: .leading, spacing: 12) {
            Text("Where should organized files go?")
            Picker("", selection: profile.destination.kind) {
                Text("Into a folder I choose").tag(DestinationKind.localFolder)
                Text("Next to the files, where they already are").tag(DestinationKind.inPlace)
                Text("Ask me each time").tag(DestinationKind.askEachTime)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if p.destination.kind == .localFolder {
                HStack {
                    Text(p.destination.rootDisplayPath.map(abbreviate) ?? "No folder chosen")
                        .foregroundStyle(p.destination.rootDisplayPath == nil ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") {
                        if let url = app.chooseFolder(prompt: "Use Folder", message: "Choose where Sort puts organized files.") {
                            profile.wrappedValue.destination.rootBookmark = Bookmarks.makeOrPlain(for: url)
                            profile.wrappedValue.destination.rootDisplayPath = url.path
                        }
                    }
                }
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            Text("Files are moved, never overwritten, and every batch can be undone from Activity.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var classificationStep: some View {
        let profile = app.binding(for: app.activeProfileID)
        let p = profile.wrappedValue
        let modes: [ClassificationMode] = app.hasAPIKey ? [.category, .automatic, .project, .fileType, .date]
                                                        : [.fileType, .date]
        return VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: profile.mode) {
                ForEach(modes) { mode in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(mode.title)
                        Text(mode.explanation).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if p.mode.usesAI {
                Toggle(isOn: profile.privacy.sendContents) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let Gemini read short excerpts and previews")
                        Text("Text is read on your Mac and only a short excerpt is sent to Google. Without this, Gemini sees names and dates only.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("You can change all of this, add categories and write your own rules in Settings.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            if !app.hasAPIKey && p.mode.usesAI { profile.wrappedValue.mode = .fileType }
        }
    }

    // MARK: Actions

    private var canContinue: Bool {
        switch step {
        case 0: app.hasAPIKey
        case 1:
            app.activeProfile.destination.kind != .localFolder || app.activeProfile.destination.rootBookmark != nil
        default: true
        }
    }

    private func connect() {
        let key = keyInput
        Task {
            await app.setAPIKey(key)
            if app.connection == .connected { keyInput = "" }
        }
    }

    private func advance() {
        if step < 2 { step += 1; return }
        app.settings.onboardingCompleted = true
        app.windows.close(.onboarding)
        app.playNotchDemo()
    }
}

private struct StepIndicator: View {
    let steps: [String]
    let current: Int

    var body: some View {
        HStack(spacing: 14) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, title in
                HStack(spacing: 6) {
                    ZStack {
                        Circle().fill(index <= current ? Color.accentColor : Color.secondary.opacity(0.25))
                            .frame(width: 20, height: 20)
                        if index < current {
                            Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.white)
                        } else {
                            Text("\(index + 1)").font(.caption.weight(.semibold))
                                .foregroundStyle(index == current ? .white : .secondary)
                        }
                    }
                    Text(title).font(.callout.weight(index == current ? .semibold : .regular))
                        .foregroundStyle(index == current ? .primary : .secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Step \(index + 1) of \(steps.count): \(title)")
            }
        }
    }
}
