import SortCore
import SwiftUI

struct AIPane: View {
    @Environment(AppState.self) private var app
    @State private var keyInput = ""
    @State private var revealKey = false
    @State private var replacing = false
    @State private var cacheCount = 0
    @State private var today = UsageSummary(requests: 0, inputTokens: 0, outputTokens: 0, estimatedCost: nil)
    @State private var month = UsageSummary(requests: 0, inputTokens: 0, outputTokens: 0, estimatedCost: nil)
    @State private var confirmRemove = false

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                if app.hasAPIKey && !replacing {
                    LabeledContent("API key") {
                        HStack {
                            Image(systemName: "key.fill").foregroundStyle(.secondary)
                            Text("Saved in your Keychain")
                        }
                    }
                    ConnectionRow(status: app.connection)
                    HStack {
                        Button("Test Connection") { Task { await app.retestConnection() } }
                            .disabled(app.connection == .testing)
                        Button("Replace Key…") { replacing = true; keyInput = "" }
                        Spacer()
                        Button("Remove Key…", role: .destructive) { confirmRemove = true }
                    }
                } else {
                    LabeledContent("API key") {
                        HStack {
                            Group {
                                if revealKey { TextField("", text: $keyInput, prompt: Text("Paste your Gemini API key")) }
                                else { SecureField("", text: $keyInput, prompt: Text("Paste your Gemini API key")) }
                            }
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .onSubmit(connect)
                            Button { revealKey.toggle() } label: { Image(systemName: revealKey ? "eye.slash" : "eye") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(revealKey ? "Hide API key" : "Show API key")
                        }
                    }
                    ConnectionRow(status: app.connection)
                    HStack {
                        Link("Get an API key", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        Spacer()
                        if replacing { Button("Cancel") { replacing = false } }
                        Button("Connect", action: connect)
                            .keyboardShortcut(.defaultAction)
                            .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty || app.connection == .testing)
                    }
                }
            } header: {
                Text("Gemini")
            } footer: {
                Text("Sort talks to Google directly from your Mac. Gemini usage is billed by Google to your own account, according to your API plan.")
            }

            Section {
                Picker("Model", selection: $app.settings.selectedModel) {
                    Text(app.settings.resolvedAutomaticModel.map { "Automatic (\($0))" } ?? "Automatic").tag(String?.none)
                    if !app.availableModels.isEmpty { Divider() }
                    ForEach(ModelRegistry.suitableModels(app.availableModels)) { model in
                        Text("\(model.displayName ?? model.modelID)  ·  \(ModelRegistry.tier(model.modelID).title)")
                            .tag(Optional(model.modelID))
                    }
                }
                .disabled(!app.hasAPIKey)
            } footer: {
                Text("Automatic picks the lowest-cost current model, which handles most files well. Choose a stronger model for harder sorting.")
            }

            Section("Usage on this Mac") {
                UsageRow(title: "Today", summary: today)
                UsageRow(title: "This month", summary: month)
                if let table = PriceTable.bundled() {
                    Text("Cost is an estimate from Google's published prices as of \(table.verifiedOn). Check your Google account for actual charges.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                LimitField(title: "Requests per day", value: $app.settings.usageLimits.dailyRequests)
                LimitField(title: "Tokens per day", value: $app.settings.usageLimits.dailyTokens)
                LabeledContent("Estimated spend per month") {
                    TextField("", value: $app.settings.usageLimits.monthlyCostLimit, format: .currency(code: "USD"))
                        .multilineTextAlignment(.trailing).frame(width: 110)
                }
            } header: {
                Text("Limits")
            } footer: {
                Text("Sort stops calling Gemini when a limit is reached. Use 0 for no limit.")
            }

            Section {
                LabeledContent("Remembered classifications", value: "\(cacheCount)")
                Button("Clear Classification Cache") {
                    try? app.env.cache.clear()
                    refresh()
                }
            } footer: {
                Text("Sort remembers answers for files it has seen, so unchanged files aren't sent again.")
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: app.historyRevision) { refresh() }
        .confirmationDialog("Remove your Gemini API key?", isPresented: $confirmRemove) {
            Button("Remove Key", role: .destructive) { app.removeAPIKey() }
        } message: {
            Text("Sorting by type or date keeps working. AI sorting stops until you add a key.")
        }
    }

    private func connect() {
        let key = keyInput
        Task {
            await app.setAPIKey(key)
            if app.connection == .connected { keyInput = ""; replacing = false; revealKey = false }
            refresh()
        }
    }

    private func refresh() {
        cacheCount = app.env.cache.count()
        today = app.env.usage.today()
        month = app.env.usage.thisMonth()
    }
}

struct ConnectionRow: View {
    let status: ConnectionStatus

    var body: some View {
        LabeledContent("Status") {
            switch status {
            case .unknown: Text("Not connected").foregroundStyle(.secondary)
            case .testing:
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…") }
            case .connected:
                Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            }
        }
    }
}

private struct UsageRow: View {
    let title: String
    let summary: UsageSummary

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(summary.requests) requests · \(summary.totalTokens.formatted()) tokens").monospacedDigit()
                if let cost = summary.estimatedCost {
                    Text("about \(cost.formatted(.currency(code: "USD").precision(.fractionLength(2...4))))")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }
}

private struct LimitField: View {
    let title: String
    @Binding var value: Int

    var body: some View {
        LabeledContent(title) {
            TextField("", value: $value, format: .number)
                .multilineTextAlignment(.trailing)
                .frame(width: 110)
        }
    }
}
