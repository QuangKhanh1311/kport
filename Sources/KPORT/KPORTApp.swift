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
            .background(WindowOpenerBridge())
        }
        .menuBarExtraStyle(.window)

        // Same panel as a normal window: reachable even when the menu bar icon is hidden
        // behind the notch or by a crowded menu bar. Shown on reopen (Spotlight/Finder/`open`).
        Window("KPORT", id: "panel") {
            MenuPanel(onQuit: quit)
                .environmentObject(model)
                .environmentObject(ui)
                .background(WindowOpenerBridge())
        }
        .windowResizability(.contentSize)
        .defaultPosition(.topTrailing)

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

    /// Set by WindowOpenerBridge once SwiftUI has an `openWindow` action available.
    static var openPanel: (() -> Void)?
    private static let firstLaunchKey = "didShowPanelOnFirstLaunch"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Self.firstLaunchKey) {
            defaults.set(true, forKey: Self.firstLaunchKey)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Self.showPanel() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.showPanel()
        return false
    }

    static func showPanel() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("panel") == true || $0.title == "KPORT" }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openPanel?()
        }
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

/// Captures SwiftUI's `openWindow` so AppKit code (reopen handler) can open the panel window.
private struct WindowOpenerBridge: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onAppear { KPORTAppDelegate.openPanel = { openWindow(id: "panel") } }
    }
}
