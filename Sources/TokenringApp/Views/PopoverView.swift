import AppKit
import SwiftUI
import TokenringCore

struct PopoverView: View {
    let model: AppModel

    private var showingSettings: Bool { model.showingSettings }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(spacing: 12) {
                header(now: context.date)

                if showingSettings {
                    SettingsPanel(model: model) {
                        withAnimation(.snappy) { model.showingSettings = false }
                    }
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                } else if model.isLoading {
                    loading
                } else {
                    ForEach(model.settings.enabledProviders, id: \.self) { provider in
                        ProviderCard(card: model.card(for: provider, now: context.date), now: context.date, model: model)
                            .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    }
                }

                footer
            }
            .padding(14)
            .frame(width: 368)
            .fixedSize(horizontal: false, vertical: true)
            .animation(.snappy, value: model.settings.enabledProviders)
        }
    }

    private func header(now: Date) -> some View {
        HStack(spacing: 8) {
            AppMark()
            Text("Tokenring")
                .font(.system(size: 15, weight: .bold, design: .rounded))
            Spacer()
            if let generated = model.snapshot?.generatedAt {
                Text("Updated \(AppModel.ago(now.timeIntervalSince(generated)))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Button {
                withAnimation(.spring(duration: 0.4, bounce: 0.3)) { model.showingSettings.toggle() }
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13, weight: .medium))
                    .rotationEffect(.degrees(showingSettings ? 120 : 0))
                    .animation(.spring(duration: 0.55, bounce: 0.35), value: showingSettings)
            }
            .buttonStyle(ChipButtonStyle(
                isHovered: model.hoveredControl == "settings",
                isActive: showingSettings,
                tint: .accentColor,
                iconOnly: true
            ))
            .onHover { model.setHovered("settings", $0) }
            .help(showingSettings ? "Close settings" : "Settings")
            .accessibilityLabel(showingSettings ? "Close settings" : "Settings")
        }
        .padding(.horizontal, 4)
    }

    private var loading: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Reading your logs…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 140)
        .card()
    }

    private var footer: some View {
        HStack {
            RefreshButton(model: model)
            Spacer()
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power")
            }
            .buttonStyle(ChipButtonStyle(isHovered: model.hoveredControl == "quit", tint: Theme.red))
            .onHover { model.setHovered("quit", $0) }
            .keyboardShortcut("q")
        }
        .padding(.horizontal, 2)
    }
}

/// Small logo: two concentric arcs in the tools' colours.
struct AppMark: View {
    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(Provider.claude.tint, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .trim(from: 0, to: 0.45)
                .stroke(Provider.codex.tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(4.5)
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// Spins while syncing, then shows a checkmark and "Updated" for a moment.
private struct RefreshButton: View {
    let model: AppModel

    private var feedback: AppModel.RefreshFeedback { model.refreshFeedback }

    var body: some View {
        Button {
            model.refreshFromButton()
        } label: {
            HStack(spacing: 5) {
                icon
                Text(title)
                    .contentTransition(.opacity)
            }
            .animation(.snappy, value: feedback)
        }
        .buttonStyle(ChipButtonStyle(
            isHovered: model.hoveredControl == "refresh",
            isActive: feedback == .done,
            tint: feedback == .done ? Color.green : .accentColor
        ))
        .onHover { model.setHovered("refresh", $0) }
        .keyboardShortcut("r")
        .help("Re-read your logs and re-check limits (⌘R)")
    }

    @ViewBuilder private var icon: some View {
        let symbol = feedback == .done ? "checkmark" : "arrow.clockwise"
        if #available(macOS 15.0, *) {
            Image(systemName: symbol)
                .fontWeight(.semibold)
                .symbolEffect(.rotate.byLayer, options: .repeat(.continuous), isActive: feedback == .syncing)
                .contentTransition(.symbolEffect(.replace.downUp))
        } else {
            Image(systemName: symbol)
                .fontWeight(.semibold)
                .symbolEffect(.pulse, options: .repeating, isActive: feedback == .syncing)
                .contentTransition(.symbolEffect(.replace.downUp))
        }
    }

    private var title: String {
        switch feedback {
        case .idle: "Refresh"
        case .syncing: "Refreshing…"
        case .done: "Updated"
        }
    }
}
