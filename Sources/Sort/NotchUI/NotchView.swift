import SortCore
import SwiftUI

struct NotchView: View {
    let geometry: NotchGeometry
    @Bindable var model: NotchModel
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: NotchState { model.displayedState(for: geometry.displayID) }

    var body: some View {
        let size = model.contentSize(for: geometry)
        let expanded = !state.isIdle
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                NotchShape(shoulderRadius: Tokens.shoulderRadius,
                           bottomRadius: expanded ? Tokens.expandedBottomRadius : Tokens.idleBottomRadius)
                    .fill(Tokens.notchFill)
                if expanded {
                    content
                        .padding(.top, geometry.topInset + 8)
                        .padding(.horizontal, Tokens.shoulderRadius + 18)
                        .padding(.bottom, 14)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }
            .frame(width: size.width, height: size.height)
            .shadow(color: .black.opacity(expanded ? 0.35 : 0), radius: 12, y: 6)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .notchAnimation(state, reduceMotion: reduceMotion)
        .notchAnimation(model.hoveredTarget, reduceMotion: reduceMotion)
        .environment(\.colorScheme, .dark)
        .onHover { model.pointerInside = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sort")
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .idle: EmptyView()
        case .menu: MenuContent()
        case .dragging: DropTargets(hovered: model.hoveredTarget)
        case .processing(let p): ProgressContent(progress: p, title: processingTitle(p), cancellable: true)
        case .organizing(let p): ProgressContent(progress: p, title: "Organizing \(p.done) of \(p.total) files", cancellable: false)
        case .review(let total, let rows, let attention): ReviewContent(total: total, rows: rows, attention: attention)
        case .completed(let count, let failed): CompletedContent(count: count, failed: failed)
        case .undone(let count):
            StatusLine(symbol: "arrow.uturn.backward.circle.fill", tint: Tokens.onNotchPrimary,
                       title: count == 1 ? "1 file put back" : "\(count) files put back")
        case .message(let text, let recovery): MessageContent(text: text, recovery: recovery)
        case .hint(let text):
            StatusLine(symbol: "arrow.down.to.line.compact", tint: Tokens.onNotchPrimary, title: text)
        }
    }

    private func processingTitle(_ p: JobProgress) -> String {
        switch p.stage {
        case .discovering: p.total > 0 ? "Found \(p.total) files" : "Finding files"
        case .understanding: "Reading \(p.done) of \(p.total) files"
        case .classifying: "Understanding \(p.done) of \(p.total) files"
        case .planning: "Checking destinations"
        default: p.stage.title
        }
    }
}

// MARK: - States

private struct DropTargets: View {
    let hovered: DropTarget?
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 8) {
            target(.smartSort, symbol: "sparkles", title: "Smart Sort", subtitle: app.activeProfile.name)
            target(.googleDrive, symbol: "icloud.and.arrow.up", title: "Google Drive", subtitle: "Coming soon", enabled: false)
            target(.chooseFolder, symbol: "folder", title: "Choose Folder", subtitle: "Pick a place")
        }
        .frame(maxHeight: .infinity)
    }

    private func target(_ t: DropTarget, symbol: String, title: String, subtitle: String, enabled: Bool = true) -> some View {
        let isHovered = hovered == t && enabled
        return VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .regular))
                .symbolEffect(.bounce, value: isHovered)
            Text(title).font(.callout.weight(.semibold))
            Text(subtitle).font(.caption).foregroundStyle(Tokens.onNotchSecondary).lineLimit(1)
        }
        .foregroundStyle(enabled ? Tokens.onNotchPrimary : Tokens.onNotchTertiary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(isHovered ? Tokens.onNotchHighlight : .clear))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Tokens.onNotchHairline, lineWidth: isHovered ? 0 : 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(subtitle)")
    }
}

private struct ProgressContent: View {
    let progress: JobProgress
    let title: String
    let cancellable: Bool
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.callout.weight(.medium)).monospacedDigit()
                Spacer()
                if cancellable {
                    Button("Cancel") { app.cancelJob() }
                        .buttonStyle(NotchButtonStyle(prominent: false))
                        .keyboardShortcut(.cancelAction)
                }
            }
            ProgressBar(fraction: progress.total == 0 ? nil : progress.fraction)
        }
        .foregroundStyle(Tokens.onNotchPrimary)
        .accessibilityElement(children: .combine)
        .accessibilityValue(progress.total == 0 ? "" : "\(Int(progress.fraction * 100)) percent")
    }
}

private struct ProgressBar: View {
    let fraction: Double?
    @State private var phase: CGFloat = -0.3

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Tokens.onNotchHairline)
                if let fraction {
                    Capsule().fill(Tokens.onNotchPrimary)
                        .frame(width: max(4, geo.size.width * fraction))
                        .animation(.easeOut(duration: 0.25), value: fraction)
                } else {
                    Capsule().fill(Tokens.onNotchSecondary)
                        .frame(width: geo.size.width * 0.3)
                        .offset(x: geo.size.width * phase)
                        .onAppear {
                            withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { phase = 1 }
                        }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 4)
    }
}

private struct ReviewContent: View {
    let total: Int
    let rows: [SummaryRow]
    let attention: Int
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(total == 1 ? "1 file ready to organize" : "\(total) files ready to organize")
                    .font(.callout.weight(.semibold)).monospacedDigit()
                Spacer()
                if attention > 0 {
                    Label("\(attention) to check", systemImage: "exclamationmark.circle.fill")
                        .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(Tokens.warning)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows.prefix(3)) { row in
                    HStack {
                        Text(row.name).lineLimit(1)
                        Spacer()
                        Text("\(row.count)").monospacedDigit().foregroundStyle(Tokens.onNotchSecondary)
                    }
                    .font(.callout)
                }
                if rows.count > 3 {
                    Text(rows.count - 3 == 1 ? "and 1 more folder" : "and \(rows.count - 3) more folders").font(.caption).foregroundStyle(Tokens.onNotchTertiary)
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { app.discardJob() }.buttonStyle(NotchButtonStyle(prominent: false))
                Spacer()
                Button("Review") { app.openReview() }.buttonStyle(NotchButtonStyle(prominent: false))
                // No Return shortcut: the notch panel can hold key focus while another app is in
                // front, and a stray Return must never move files.
                Button("Organize") { app.organizeCurrentJob() }
                    .buttonStyle(NotchButtonStyle(prominent: true))
            }
        }
        .foregroundStyle(Tokens.onNotchPrimary)
    }
}

private struct CompletedContent: View {
    let count: Int
    let failed: Int
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: failed == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(failed == 0 ? Tokens.success : Tokens.warning)
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(count == 1 ? "1 file organized" : "\(count) files organized").font(.callout.weight(.semibold)).monospacedDigit()
                if failed > 0 {
                    Text("\(failed) couldn't be moved").font(.caption).foregroundStyle(Tokens.onNotchSecondary)
                }
            }
            Spacer()
            Button("View files") { app.revealLastResult() }.buttonStyle(NotchButtonStyle(prominent: false))
            Button("Undo") { app.undoLastBatch() }.buttonStyle(NotchButtonStyle(prominent: false))
        }
        .foregroundStyle(Tokens.onNotchPrimary)
        .frame(maxHeight: .infinity)
    }
}

private struct MessageContent: View {
    let text: String
    let recovery: SortError.Recovery
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tokens.warning).font(.title3)
            Text(text).font(.callout).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let action = actionTitle {
                Button(action) { app.performRecovery(recovery) }.buttonStyle(NotchButtonStyle(prominent: true))
            }
            Button { app.collapseNotch() } label: { Image(systemName: "xmark") }
                .buttonStyle(NotchButtonStyle(prominent: false))
                .accessibilityLabel("Dismiss")
        }
        .foregroundStyle(Tokens.onNotchPrimary)
        .frame(maxHeight: .infinity)
    }

    private var actionTitle: String? {
        switch recovery {
        case .openAISettings: "Open Settings"
        case .openPrivacySettings: "Privacy Settings"
        case .openDestinationSettings: "Choose Folder"
        case .retry: "Try Again"
        case .review: "Review"
        case .none: nil
        }
    }
}

private struct MenuContent: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sort with").font(.caption).foregroundStyle(Tokens.onNotchSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(app.profiles) { profile in
                        let selected = profile.id == app.activeProfileID
                        Button { app.activeProfileID = profile.id } label: {
                            Text(profile.name).lineLimit(1)
                        }
                        .buttonStyle(NotchButtonStyle(prominent: selected))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            Text(app.activeProfile.mode.explanation).font(.caption).foregroundStyle(Tokens.onNotchTertiary).lineLimit(1)
            Spacer(minLength: 0)
            HStack {
                Button("Organize Files…") { app.chooseFilesToOrganize() }.buttonStyle(NotchButtonStyle(prominent: false))
                Spacer()
                Button("Activity") { app.openActivity() }.buttonStyle(NotchButtonStyle(prominent: false))
                Button("Settings") { app.openSettings() }.buttonStyle(NotchButtonStyle(prominent: false))
            }
        }
        .foregroundStyle(Tokens.onNotchPrimary)
    }
}

private struct StatusLine: View {
    let symbol: String
    let tint: Color
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).font(.title3)
            Text(title).font(.callout.weight(.semibold))
            Spacer()
        }
        .foregroundStyle(Tokens.onNotchPrimary)
        .frame(maxHeight: .infinity)
    }
}

/// Compact capsule buttons that read on black.
struct NotchButtonStyle: ButtonStyle {
    var prominent: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(prominent ? .semibold : .regular))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .foregroundStyle(prominent ? Color.black : Tokens.onNotchPrimary)
            .background(Capsule().fill(prominent ? Color.white.opacity(configuration.isPressed ? 0.75 : 1)
                                                 : Color.white.opacity(configuration.isPressed ? 0.24 : (hovering ? 0.18 : 0.12))))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}
