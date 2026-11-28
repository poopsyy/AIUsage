import AppKit
import SwiftUI
import UsageCore

struct SettingsView: View {
    @ObservedObject var store: MonitorStore
    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: Binding(get: { store.appearance }, set: { store.setAppearance($0) })) {
                    ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Launch at login", isOn: Binding(get: { store.loginEnabled }, set: { store.setLogin($0) }))
                Toggle("Check for updates", isOn: Binding(get: { store.updateChecksEnabled }, set: { store.setUpdateChecks($0) }))
                    .help("Once a day, asks GitHub if a newer version exists.")
                Toggle("Low limit alerts", isOn: Binding(get: { store.alertsEnabled }, set: { value in Task { await store.setAlerts(value) } }))
                    .help("Notifies you at 80% and 95% used.")
                if !store.notificationStatus.isEmpty {
                    Text(store.notificationStatus).font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("General") }

            ForEach(ProviderID.allCases, id: \.self) { provider in
                toolSection(provider)
            }

            Section("Program Locations") {
                ForEach(ProviderID.allCases, id: \.self) { provider in
                    locationRow(provider)
                }
            }

            Section {
                if let message = store.settingsMessage {
                    Text(message).font(.caption).foregroundStyle(store.settingsError ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Open Data Folder") { store.openDataFolder() }
                        .help("Saved readings, alert history, the token count cache and status line backups. Your logins stay with Claude Code and Codex.")
                    Button("Quit AI Usage") { NSApp.terminate(nil) }
                }
            } footer: {
                if store.preview { Text("Sample data").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 470)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(store.preview)
        .task { if !store.preview { await store.updateNotificationStatus() } }
    }

    private func toolSection(_ provider: ProviderID) -> some View {
        let state = store.providers[provider] ?? ProviderState()
        return Section {
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    Label(store.status(provider), systemImage: statusIcon(state))
                        .labelStyle(StatusLabelStyle(color: statusColor(state)))
                    if state.phase == .signInRequired {
                        Button("Sign In") { store.signIn(provider) }.buttonStyle(.borderedProminent)
                    }
                    if state.phase == .signingIn {
                        Button("Cancel") { store.cancelSignIn(provider) }.help("Finish in your browser.")
                    }
                }
            }
            .help(provider == .claude
                  ? "Uses your Claude Code login to read your limits from Anthropic. Anthropic hasn't published this, so it can change."
                  : "Uses your Codex login to read your limits.")
            if let error = state.error, !state.connected {
                Text(error).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Check limits", isOn: Binding(get: { state.phase != .paused }, set: { store.setPaused(provider, !$0) }))
                .help("Turn off to stop checks and alerts for \(provider.title). It stays signed in.")
            if provider == .claude {
                Toggle("Status line backup", isOn: Binding(get: { store.statusLineEnabled }, set: { store.setStatusLine($0) }))
                    .help("Edits Claude Code's settings to read limits from its status line when the main reading fails. Your own status line keeps working. Turn off to restore it as it was.")
            }
        } header: {
            Label { Text(provider.title) } icon: { ProviderIcon(provider: provider, size: 18) }
        }
    }

    private func locationRow(_ provider: ProviderID) -> some View {
        let path = provider == .claude ? store.claudePath : store.codexPath
        let name = provider == .claude ? "Claude Code" : "Codex"
        return HStack(spacing: 8) {
            Text(name).fixedSize()
            Spacer(minLength: 12)
            Text(path.isEmpty ? "Automatic" : path)
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary)
                .help(path.isEmpty ? "Found automatically." : path)
            if !path.isEmpty {
                Button("Reset") {
                    if provider == .claude { store.claudePath = "" } else { store.codexPath = "" }
                    store.savePath(provider)
                }
                .fixedSize()
                .help("Find it automatically again.")
                .accessibilityLabel("Reset \(name) location")
            }
            Button("Choose…") { store.chooseExecutable(provider) }.fixedSize()
                .accessibilityLabel("Choose \(name) program")
        }
    }

    private func statusIcon(_ state: ProviderState) -> String {
        switch state.phase {
        case .connected: return "checkmark.circle.fill"
        case .paused: return "pause.circle.fill"
        case .signingIn: return "arrow.triangle.2.circlepath"
        case .signInRequired: return "person.crop.circle.badge.exclamationmark"
        case .notInstalled, .unsupported: return "minus.circle.fill"
        case .unavailable: return state.error == nil ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle.fill"
        }
    }

    private func statusColor(_ state: ProviderState) -> Color {
        switch state.phase {
        case .connected: return .green
        case .unavailable where state.error != nil: return .orange
        case .signInRequired: return .orange
        default: return .secondary
        }
    }
}

/// Colors only the status icon, so the text stays readable.
private struct StatusLabelStyle: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.foregroundStyle(color)
            configuration.title
        }
    }
}
