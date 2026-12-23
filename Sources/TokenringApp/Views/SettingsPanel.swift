import SwiftUI
import TokenringCore

struct SettingsPanel: View {
    let model: AppModel
    let onDone: () -> Void

    private var settings: AppSettings { model.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            section("Tools") {
                ForEach(Provider.allCases, id: \.self) { provider in
                    toolToggle(provider)
                }
                Text("At least one tool stays on, so the menu bar item never disappears.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            section("Menu bar") {
                Picker("Style", selection: Binding(
                    get: { settings.menuBarStyle },
                    set: { settings.menuBarStyle = $0 }
                )) {
                    ForEach(AppSettings.MenuBarStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            section("Claude limits") {
                Toggle(isOn: Binding(
                    get: { settings.useClaudeEndpoint },
                    set: { model.setUseClaudeEndpoint($0) }
                )) {
                    Text("Fetch 5-hour and weekly limits")
                        .font(.callout)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                Text("Uses Claude Code's saved login with Anthropic's unofficial usage endpoint, every 3 minutes. Nothing else leaves your Mac.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
            }
        }
        .card()
    }

    private func toolToggle(_ provider: Provider) -> some View {
        let isOnlyEnabled = settings.enabledProviders == [provider]
        return Toggle(isOn: Binding(
            get: { settings.isEnabled(provider) },
            set: { model.setVisible(provider, $0) }
        )) {
            HStack(spacing: 8) {
                Image(systemName: provider.symbol)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(provider.tint)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(provider.displayName)
                        .font(.callout)
                    Text(settings.isInstalled(provider) ? "Found on this Mac" : "Not found on this Mac")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .help(isOnlyEnabled ? "Turn on another tool before turning this one off" : "")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            content()
        }
    }
}
