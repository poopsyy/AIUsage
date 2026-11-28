import AppKit
import SwiftUI
import UsageCore

struct SettingsView: View {
    @ObservedObject var store: MonitorStore
    var body: some View {
        Form {
            if store.preview { Text("Sample data").font(.caption).foregroundStyle(.secondary) }
            Section {
                Picker("Appearance", selection: Binding(get: { store.appearance }, set: { store.setAppearance($0) })) {
                    ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Launch at login", isOn: Binding(get: { store.loginEnabled }, set: { store.setLogin($0) }))
                Toggle("Check for updates", isOn: Binding(get: { store.updateChecksEnabled }, set: { store.setUpdateChecks($0) }))
                    .help("Once a day, asks GitHub if a newer version exists.")
                Toggle("Low limit alerts", isOn: Binding(get: { store.alertsEnabled }, set: { value in Task { await store.setAlerts(value) } }))
                if !store.notificationStatus.isEmpty {
                    Text(store.notificationStatus).font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("General") }

            ForEach(ProviderID.allCases, id: \.self) { provider in
                Section {
                    let state = store.providers[provider] ?? ProviderState()
                    Text(provider == .claude ? "Uses your Claude Code login" : "Uses your Codex login").font(.caption).foregroundStyle(.secondary)
                    Label(store.status(provider), systemImage: state.connected ? "checkmark.circle.fill" : "person.crop.circle")
                        .help(provider == .claude
                              ? "Uses your Claude Code login to read your limits from Anthropic. Anthropic hasn't published this, so it can change."
                              : "Uses your Codex login to read your limits.")
                    if let error = state.error { Text(error).font(.caption).foregroundStyle(.secondary) }
                    HStack {
                        TextField("Program location", text: provider == .claude ? $store.claudePath : $store.codexPath, prompt: Text("Found automatically"))
                            .textFieldStyle(.roundedBorder).onSubmit { store.savePath(provider) }
                            .accessibilityLabel("\(provider == .claude ? "Claude Code" : "Codex") program location")
                            .help("Leave blank to find it automatically")
                        Button("Choose…") { store.chooseExecutable(provider) }
                    }
                    HStack {
                        Button("Save") { store.savePath(provider) }.help("Save the location and check again.")
                        if state.phase == .signInRequired {
                            Button("Sign in") { store.signIn(provider) }.buttonStyle(.borderedProminent)
                        }
                        if state.phase == .signingIn { Button("Cancel sign-in") { store.cancelSignIn(provider) } }
                        Spacer()
                        Button {
                            store.setPaused(provider, state.phase != .paused)
                        } label: {
                            Label(state.phase == .paused ? "Resume" : "Pause", systemImage: state.phase == .paused ? "play.fill" : "pause.fill")
                        }.help(state.phase == .paused ? "Start checking \(provider.title) again" : "Stop checking \(provider.title) for now")
                    }
                    if state.phase == .signingIn { Text("Finish in your browser").font(.caption).foregroundStyle(.secondary) }
                    if provider == .claude {
                        Toggle("Status line backup", isOn: Binding(get: { store.statusLineEnabled }, set: { store.setStatusLine($0) }))
                        Text("Edits Claude Code's settings").font(.caption).foregroundStyle(.secondary)
                            .help("Reads limits from Claude Code's status line when the main reading fails. Your own status line keeps working. Turn off to restore it as it was.")
                    }
                } header: {
                    Label { Text(provider.title) } icon: { ProviderIcon(provider: provider, size: 18) }
                }
            }

            Section {
                Button("Open data folder") { store.openDataFolder() }
                    .help("Saved readings, alert history, the token count cache and status-line backups. Your logins stay with Claude Code and Codex.")
            } header: { Text("Local data") }

            if let message = store.settingsMessage {
                Text(message).font(.caption).foregroundStyle(store.settingsError ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                HStack {
                    Spacer()
                    Button("Quit AI Usage") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped).frame(width: 540, height: 760)
        .disabled(store.preview)
        .task { if !store.preview { await store.updateNotificationStatus() } }
    }
}
