import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings
    let model: HeadroomModel
    @Environment(\.openWindow) private var openWindow

    @State private var patternsText = ""
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemMessage: String?

    private static let appVersion =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"

    var body: some View {
        Form {
            Section("Headroom") {
                LabeledContent("Safety buffer") {
                    Stepper(value: $settings.safetyBufferGB, in: 0...16, step: 0.5) {
                        Text(gb(settings.safetyBufferGB)).monospacedDigit()
                    }
                }
                Text("Held back from the headroom number so it shows how much more apps can use comfortably, not how much until zero.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LabeledContent("Refresh every") {
                    Stepper(value: $settings.refreshInterval, in: 1...30, step: 1) {
                        Text("\(Int(settings.refreshInterval)) s").monospacedDigit()
                    }
                    .onChange(of: settings.refreshInterval) { model.refreshIntervalChanged() }
                }
                Toggle("Show headroom as a percentage of RAM in the menu bar", isOn: $settings.showPercent)
            }

            Section("Alerts") {
                Toggle("Notify when headroom is low or pressure is critical", isOn: $settings.alertsEnabled)
                    .onChange(of: settings.alertsEnabled) { _, enabled in
                        if enabled { model.alerts.requestAuthorizationIfNeeded() }
                    }
                LabeledContent("Low-headroom threshold") {
                    Stepper(value: $settings.alertThresholdGB, in: 0.5...32, step: 0.5) {
                        Text(gb(settings.alertThresholdGB)).monospacedDigit()
                    }
                }
                .disabled(!settings.alertsEnabled)
                Text("At most one notification every 5 minutes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("General") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginItemMessage {
                    Text(loginItemMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if SMAppService.mainApp.status == .requiresApproval {
                        Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
            }

            #if !RAMRAIDER_APP_STORE
            Section("AI assistants (MCP)") {
                Text("Let Claude Code, Claude Desktop or Codex diagnose why your Mac is slow, using the MCP server built into RamRaider. ChatGPT can use a copied report.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Show How to Connect…") {
                    NSApp.activate()
                    openWindow(id: MCPHelpView.windowID)
                }
            }

            Section {
                TextEditor(text: $patternsText)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 140)
                    .accessibilityLabel("LLM process names, one per line")
                    .onChange(of: patternsText) { _, text in
                        settings.llmPatterns = text
                            .split(whereSeparator: \.isNewline)
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                    }
                HStack {
                    Text("One name per line. Matches process names, app names, and Python script names (e.g. mlx_lm.server). Used when no runtime API answers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset to Defaults") {
                        patternsText = LLMNameMatcher.defaultPatterns.joined(separator: "\n")
                    }
                }
            } header: {
                Text("LLM process names")
            }
            #endif

            Section("About") {
                LabeledContent("Version", value: Self.appVersion)
                Text("RamRaider © SMG Mediaworks LLC")
                    .foregroundStyle(.secondary)
                Button("Show About RamRaider…") {
                    NSApp.activate()
                    NSApp.orderFrontStandardAboutPanel(nil)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        #if !RAMRAIDER_APP_STORE
        .frame(minHeight: 560)
        #endif
        .onAppear {
            #if !RAMRAIDER_APP_STORE
            patternsText = settings.llmPatterns.joined(separator: "\n")
            #endif
            launchAtLogin = SMAppService.mainApp.status == .enabled
            updateLoginItemMessage()
        }
    }

    private func gb(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " GB"
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled, service.status != .enabled {
                try service.register()
            } else if !enabled, service.status == .enabled {
                try service.unregister()
            }
            updateLoginItemMessage()
        } catch {
            loginItemMessage = "Couldn't change the login item: \(error.localizedDescription)"
            launchAtLogin = service.status == .enabled
        }
    }

    private func updateLoginItemMessage() {
        switch SMAppService.mainApp.status {
        case .requiresApproval:
            loginItemMessage = "macOS needs you to approve RamRaider in System Settings › General › Login Items."
        case .notFound:
            loginItemMessage = launchAtLogin ? "macOS couldn't find the app bundle. Move RamRaider to /Applications and try again." : nil
        default:
            loginItemMessage = nil
        }
    }
}
