import AppKit
import SwiftUI

@main
@MainActor
struct KPORTApp: App {
    @NSApplicationDelegateAdaptor(KPORTAppDelegate.self) private var delegate
    @StateObject private var model: AppModel
    @StateObject private var ui = UIState()

    init() {
        let model = AppModel()
        _model = StateObject(wrappedValue: model)
        delegate.model = model
        model.notify = Notifier.post
        Notifier.setup()
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(onQuit: quit)
                .environmentObject(model)
                .environmentObject(ui)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                if model.runningRegistryCount > 0 {
                    Text("\(model.runningRegistryCount)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                }
            }
            .accessibilityLabel("KPORT, \(model.runningRegistryCount) services running")
        }
        .menuBarExtraStyle(.window)

        Window("KPORT Settings", id: "settings") {
            SettingsView()
                .environmentObject(model)
                .environmentObject(ui)
        }
        .defaultSize(width: 820, height: 640)
        .windowResizability(.contentMinSize)

        Window("Logs", id: "logs") {
            LogsView()
                .environmentObject(model)
                .environmentObject(ui)
        }
        .defaultSize(width: 780, height: 480)
    }

    private func quit() {
        guard !ui.quitting else { return }
        ui.quitting = true
        Task {
            await model.shutdown()
            delegate.didShutdown = true
            NSApp.terminate(nil)
        }
    }
}

@MainActor
final class KPORTAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    var didShutdown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !didShutdown, let processes = model?.processes else { return }
        // AppModel.shutdown() delegates to stopAll(). Capture its thread-safe controller
        // before blocking: awaiting the main-actor model here would deadlock the semaphore.
        let finished = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await processes.stopAll()
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + 4.8)
    }
}
