import SwiftUI

@main
struct RamRaiderApp: App {
    @State private var settings: AppSettings
    @State private var model: HeadroomModel

    init() {
        let settings = AppSettings()
        let model = HeadroomModel(settings: settings)
        // Unit tests are hosted inside the app; don't start timers or ask for notifications there.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            model.start()
            if let directory = SnapshotRenderer.directoryArgument() {
                SnapshotRenderer.run(model: model, into: directory)
            }
        }
        _settings = State(initialValue: settings)
        _model = State(initialValue: model)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(settings: settings, model: model)
        }

        Window("Connect AI Assistants", id: MCPHelpView.windowID) {
            MCPHelpView()
        }
        .windowResizability(.contentSize)
    }
}
