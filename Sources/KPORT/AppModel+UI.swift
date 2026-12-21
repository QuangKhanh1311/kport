import AppKit
import KPortCore
import SwiftUI

/// Window selection and unsaved editor state, separate from process management.
@MainActor
public final class UIState: ObservableObject {
    @Published public var editorDraft: ServiceConfig?
    @Published public private(set) var editorRevision = UUID()
    @Published public var logServiceID: UUID?
    @Published public var quitting = false

    public init() {}

    public func edit(_ service: ServiceConfig) {
        editorDraft = service
        editorRevision = UUID()
    }

    public func add() {
        edit(ServiceConfig(name: "", directory: NSHomeDirectory(), command: ""))
    }
}

extension AppModel {
    var runningRegistryCount: Int { groups.reduce(0) { $0 + $1.runningCount } }
}

@MainActor
enum UIActions {
    static func url(for port: Int) -> URL? { URL(string: "http://localhost:\(port)") }

    static func browse(_ port: Int) {
        if let url = url(for: port) { NSWorkspace.shared.open(url) }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([
            URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        ])
    }

    static func terminal(_ directory: String, model: AppModel) {
        let path = (directory as NSString).expandingTildeInPath
        Task {
            do {
                let result = try await Shell.run("/usr/bin/open", ["-a", "Terminal", path])
                if result.status != 0 {
                    model.lastError = "Could not open Terminal: \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
                }
            } catch { model.lastError = error.localizedDescription }
        }
    }

    static func chooseFolder(startingAt path: String? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose folder"
        if let path {
            panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return panel.runModal() == .OK ? panel.url : nil
    }
}
