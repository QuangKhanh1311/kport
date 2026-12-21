import KPortCore
import SwiftUI

struct LogsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var ui: UIState
    @State private var text = ""
    @State private var revision = -1
    @State private var bufferID: ObjectIdentifier?
    @State private var autoScroll = true

    private var service: ServiceConfig? { model.services.first { $0.id == ui.logServiceID } }
    private var commandServices: [ServiceConfig] { model.services.filter { $0.kind == .command } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Service", selection: $ui.logServiceID) {
                    Text("Select a service").tag(Optional<UUID>.none)
                    ForEach(commandServices) { service in Text(service.name).tag(Optional(service.id)) }
                }
                .frame(maxWidth: 270)
                Spacer(minLength: 0)
                Toggle("Auto-scroll", isOn: $autoScroll).toggleStyle(.checkbox)
                Button("Clear") {
                    if let service { model.log(for: service)?.clear(); refreshLog() }
                }
                .disabled(service.flatMap { model.log(for: $0) } == nil)
                Button("Copy all") {
                    if let service { UIActions.copy(model.log(for: service)?.snapshot().joined(separator: "\n") ?? "") }
                }
                .disabled(text.isEmpty)
                Button("Open in Terminal") {
                    if let service { UIActions.terminal(service.directory, model: model) }
                }
                .disabled(service == nil)
            }
            .controlSize(.small).padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(text.isEmpty ? "No log output yet. Start this service from KPORT to capture its output." : text)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(text.isEmpty ? Color.secondary : Color.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(height: 1).id("log-bottom")
                    }
                    .padding(12)
                }
                .onChange(of: text) { _, _ in
                    if autoScroll { proxy.scrollTo("log-bottom", anchor: .bottom) }
                }
                .onChange(of: autoScroll) { _, enabled in
                    if enabled { proxy.scrollTo("log-bottom", anchor: .bottom) }
                }
            }
        }
        .frame(minWidth: 680, minHeight: 320)
        .onAppear {
            if ui.logServiceID == nil { ui.logServiceID = commandServices.first?.id }
        }
        .task(id: ui.logServiceID) {
            text = ""
            revision = -1
            bufferID = nil
            while !Task.isCancelled {
                refreshLog()
                do { try await Task.sleep(nanoseconds: 500_000_000) }
                catch { return }
            }
        }
    }

    private func refreshLog() {
        guard let service, let log = model.log(for: service) else {
            text = ""
            revision = -1
            bufferID = nil
            return
        }
        let identity = ObjectIdentifier(log)
        let nextRevision = log.revision
        guard identity != bufferID || nextRevision != revision else { return }
        text = log.snapshot().joined(separator: "\n")
        bufferID = identity
        revision = nextRevision
    }
}
