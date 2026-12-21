import AppKit
import KPortCore
import SwiftUI

struct MenuPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var ui: UIState
    @Environment(\.openWindow) private var openWindow
    @State private var deleting: ServiceConfig?
    @State private var refreshing = false
    @State private var loginEnabled = false
    @State private var loginNeedsApproval = false
    let onQuit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let confirmation = model.pendingKill {
                ConfirmationCard(title: confirmation.title, message: confirmation.message,
                                 actionTitle: "Kill", confirm: model.confirmKill, cancel: model.cancelKill)
                    .padding(10)
            } else if let service = deleting {
                ConfirmationCard(title: "Delete \(service.name)?",
                                 message: "This removes the registry entry and stops any process KPORT started for it.",
                                 actionTitle: "Delete", confirm: {
                    model.delete(service)
                    if ui.editorDraft?.id == service.id { ui.editorDraft = nil }
                    deleting = nil
                }, cancel: { deleting = nil })
                .padding(10)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    servicesSection
                    Divider()
                    portsSection
                    Divider()
                    dockerSection
                }
                .padding(10)
            }
            Divider()
            footer
        }
        .frame(width: 380)
        .frame(maxHeight: 600)
        .controlSize(.small)
        .disabled(ui.quitting)
        .onAppear {
            model.menuOpen = true
            updateLoginStatus()
        }
        .onDisappear { model.menuOpen = false }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Text("KPORT").font(.headline)
            Spacer()
            if refreshing { ProgressView().controlSize(.mini) }
            IconButton(title: "Refresh", symbol: "arrow.clockwise") {
                refreshing = true
                Task { await model.refresh(); refreshing = false }
            }
            .disabled(refreshing)
            IconButton(title: "Add service", symbol: "plus") {
                ui.add()
                showWindow("settings")
            }
            IconButton(title: "Settings", symbol: "gearshape") { showWindow("settings") }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var servicesSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            sectionTitle("Services")
            if model.groups.isEmpty {
                Text("Add a service with + to get started.")
                    .font(.caption).foregroundStyle(.secondary).padding(7)
            }
            ForEach(model.groups) { group in
                VStack(spacing: 1) {
                    HStack(spacing: 5) {
                        Text(group.name).font(.caption.weight(.semibold)).lineLimit(1)
                        Text("\(group.runningCount)/\(group.rows.count) running")
                            .font(.caption2).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        IconButton(title: "Start all in \(group.name)", symbol: "play.fill") {
                            model.startGroup(group)
                        }
                        .disabled(groupBusy(group) || group.runningCount == group.rows.count)
                        IconButton(title: "Stop all in \(group.name)", symbol: "stop.fill") {
                            model.stopGroup(group)
                        }
                        .disabled(groupBusy(group) || !group.rows.contains(where: { isActive($0.status) }))
                    }
                    .padding(.horizontal, 7)
                    ForEach(group.rows) { row in
                        RegistryServiceRow(row: row, edit: {
                            ui.edit(row.service)
                            showWindow("settings")
                        }, logs: {
                            ui.logServiceID = row.id
                            showWindow("logs")
                        }, delete: { deleting = row.service })
                    }
                }
            }
        }
    }

    private var portsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Other ports")
            if model.unmanagedPorts.isEmpty {
                Text("No other listening ports.").font(.caption).foregroundStyle(.secondary).padding(7)
            }
            ForEach(model.unmanagedPorts) { port in
                UnmanagedPortRow(port: port) {
                    ui.edit(model.adoptDraft(port))
                    showWindow("settings")
                }
            }
            Toggle("Show all (incl. system)", isOn: $model.showAllPorts)
                .toggleStyle(.checkbox).font(.caption).padding(.horizontal, 7).padding(.top, 3)
        }
    }

    private var dockerSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            sectionTitle("Docker")
            if !model.dockerAvailable {
                Label("Docker not running", systemImage: "shippingbox")
                    .font(.caption).foregroundStyle(.tertiary).padding(7)
            } else if model.dockerGroups.isEmpty {
                Text("No other containers.").font(.caption).foregroundStyle(.secondary).padding(7)
            } else {
                ForEach(model.dockerGroups, id: \.project) { group in
                    VStack(spacing: 1) {
                        HStack(spacing: 5) {
                            Text(group.project ?? "Containers").font(.caption.weight(.semibold)).lineLimit(1)
                            Spacer()
                            if let project = group.project {
                                let busy = model.busy.contains(project) || group.containers.contains { model.busy.contains($0.id) }
                                IconButton(title: "Start project \(project)", symbol: "play.fill") {
                                    model.composeProjectStart(project)
                                }
                                .disabled(busy)
                                IconButton(title: "Stop project \(project)", symbol: "stop.fill") {
                                    model.composeProjectStop(project)
                                }
                                .disabled(busy)
                            }
                        }
                        .padding(.horizontal, 7)
                        ForEach(group.containers) { container in
                            ContainerRow(container: container)
                                .disabled(group.project.map { model.busy.contains($0) } ?? false)
                        }
                    }
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let error = model.lastError {
                ErrorBanner(message: error) { model.lastError = nil }
            }
            HStack {
                Toggle("Launch at login", isOn: Binding(get: { loginEnabled }, set: setLoginEnabled))
                    .toggleStyle(.checkbox)
                    .disabled(!LoginItem.isBundled)
                    .help(LoginItem.isBundled ? "Launch KPORT at login. Services are never started automatically." :
                          "Available in KPORT.app. Build with make bundle and install the app first.")
                Spacer()
                if ui.quitting { ProgressView().controlSize(.mini) }
                Button(ui.quitting ? "Stopping…" : "Quit", action: onQuit)
            }
            if loginNeedsApproval {
                Button("Approve KPORT in Login Items…", action: LoginItem.openSettings)
                    .font(.caption).buttonStyle(.link)
            }
        }
        .padding(10)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 7)
    }

    private func groupBusy(_ group: ServiceGroup) -> Bool {
        group.rows.contains { model.busy.contains($0.id.uuidString) }
    }

    private func showWindow(_ id: String) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func updateLoginStatus() {
        loginEnabled = LoginItem.isEnabled || LoginItem.requiresApproval
        loginNeedsApproval = LoginItem.requiresApproval
    }

    private func setLoginEnabled(_ enabled: Bool) {
        do { try LoginItem.setEnabled(enabled) }
        catch { model.lastError = "Launch at login: \(error.localizedDescription)" }
        updateLoginStatus()
    }
}

private func isActive(_ status: ServiceStatus) -> Bool {
    switch status {
    case .running, .starting, .stopping: return true
    case .stopped, .crashed: return false
    }
}

private struct RegistryServiceRow: View {
    @EnvironmentObject private var model: AppModel
    let row: ServiceRow
    let edit: () -> Void
    let logs: () -> Void
    let delete: () -> Void

    private var service: ServiceConfig { row.service }
    private var running: Bool { if case .running = row.status { return true }; return false }

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(status: row.status)
            VStack(alignment: .leading, spacing: 4) {
                Label(service.name, systemImage: service.kind == .command ? "terminal" : "shippingbox")
                    .font(.callout).lineLimit(1)
                    .help(service.name + "\n" + service.directory)
                if !service.ports.isEmpty { PortChips(ports: service.ports, live: row.livePorts) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 1) {
                if running, service.kind == .command, let port = service.ports.first {
                    IconButton(title: "Open in browser", symbol: "arrow.up.right.square") { UIActions.browse(port) }
                }
                if service.kind == .command, model.log(for: service) != nil {
                    IconButton(title: "Show logs", symbol: "doc.text", action: logs)
                }
                IconButton(title: "Restart \(service.name)", symbol: "arrow.clockwise") { model.restart(service) }
                IconButton(title: "\(isActive(row.status) ? "Stop" : "Start") \(service.name)",
                           symbol: isActive(row.status) ? "stop.fill" : "play.fill") {
                    if isActive(row.status) { model.stop(service) } else { model.start(service) }
                }
            }
        }
        .modifier(HoverRow())
        .contextMenu {
            Button("Edit…", action: edit)
            Button("Open folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: service.expandedDirectory)) }
            Button("Open in Terminal") { UIActions.terminal(service.directory, model: model) }
            Button("Copy URL") {
                if let port = service.ports.first, let url = UIActions.url(for: port) { UIActions.copy(url.absoluteString) }
            }
            .disabled(service.ports.isEmpty)
            Divider()
            Button("Delete…", role: .destructive, action: delete)
        }
        .disabled(model.busy.contains(service.id.uuidString))
    }
}

private struct UnmanagedPortRow: View {
    @EnvironmentObject private var model: AppModel
    let port: ListeningPort
    let adopt: () -> Void

    private var killHelp: String {
        if model.canKill(port) { return "Kill \(port.processName) (pid \(port.pid))…" }
        if port.isDocker { return "Docker port forwarder: manage its container in Docker." }
        if port.isSystem { return "System processes are protected." }
        return "This process is protected or belongs to another user."
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(":\(port.port)").font(.system(.caption, design: .monospaced)).frame(width: 47, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(port.processName).font(.callout).lineLimit(1)
                if let directory = port.cwd {
                    Text((directory as NSString).lastPathComponent).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .help(port.command ?? "\(port.processName) (pid \(port.pid))")
            Spacer(minLength: 0)
            HStack(spacing: 1) {
                IconButton(title: "Open in browser", symbol: "arrow.up.right.square") { UIActions.browse(port.port) }
                IconButton(title: "Adopt as a service", symbol: "bookmark.badge.plus", action: adopt)
                Button("Kill", role: .destructive) { model.requestKill(port) }
                    .buttonStyle(.borderless)
                    .disabled(!model.canKill(port))
                    .help(killHelp)
            }
        }
        .modifier(HoverRow())
        .disabled(model.busy.contains(port.id))
    }
}

private struct ContainerRow: View {
    @EnvironmentObject private var model: AppModel
    let container: DockerContainer

    var body: some View {
        HStack(spacing: 6) {
            if model.busy.contains(container.id) {
                StatusDot(status: .starting)
            } else {
                Circle().fill(container.isRunning ? .green : .gray).frame(width: 7, height: 7)
                    .frame(width: 12).help(container.status)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(container.name).font(.callout).lineLimit(1)
                Text(container.image).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                if !container.ports.isEmpty {
                    PortChips(ports: container.ports, live: container.isRunning ? container.ports : [])
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 1) {
                IconButton(title: "Restart container", symbol: "arrow.clockwise") { model.dockerRestart(container) }
                IconButton(title: container.isRunning ? "Stop container" : "Start container",
                           symbol: container.isRunning ? "stop.fill" : "play.fill") {
                    if container.isRunning { model.dockerStop(container) } else { model.dockerStart(container) }
                }
            }
        }
        .modifier(HoverRow())
        .disabled(model.busy.contains(container.id))
    }
}
