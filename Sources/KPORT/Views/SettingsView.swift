import AppKit
import KPortCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var ui: UIState
    @State private var detection: DetectionRequest?

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                sidebar.frame(minWidth: 190, idealWidth: 220, maxWidth: 280)
                Group {
                    if let draft = ui.editorDraft {
                        ServiceEditor(service: draft)
                            .id(ui.editorRevision)
                    } else {
                        ContentUnavailableView("Select a service", systemImage: "terminal",
                                               description: Text("Select a registry entry, or use + to add or detect services."))
                    }
                }
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            }
            if let error = model.lastError {
                ErrorBanner(message: error) { model.lastError = nil }.padding(10)
            }
            Divider()
            HStack(spacing: 8) {
                Text(ConfigStore.defaultURL.path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .help(ConfigStore.defaultURL.path)
                Spacer(minLength: 0)
                Button("Reveal in Finder") { UIActions.reveal(ConfigStore.defaultURL.path) }
                    .controlSize(.small)
            }
            .padding(12)
        }
        .frame(minWidth: 740, minHeight: 560)
        .onAppear {
            if ui.editorDraft == nil, let first = model.services.first { ui.edit(first) }
        }
        .sheet(item: $detection) { DetectionSheet(request: $0) }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Services").font(.headline)
                Spacer()
                Menu {
                    Button("Add manually…") { ui.add() }
                    Button("Detect from folder…", action: detect)
                } label: { Image(systemName: "plus") }
                .menuStyle(.borderlessButton).fixedSize().help("Add service")
            }
            .padding(12)
            List(selection: Binding<UUID?>(get: { ui.editorDraft?.id }, set: { id in
                if let service = model.services.first(where: { $0.id == id }) { ui.edit(service) }
            })) {
                ForEach(model.groups) { group in
                    Section(group.name) {
                        ForEach(group.rows) { row in
                            Label(row.service.name, systemImage: row.service.kind == .command ? "terminal" : "shippingbox")
                                .lineLimit(1).tag(row.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            if model.services.isEmpty {
                Button("Add a service") { ui.add() }.padding(12)
            }
        }
    }

    private func detect() {
        guard let folder = UIActions.chooseFolder() else { return }
        detection = DetectionRequest(folder: folder, suggestions: model.suggestions(in: folder))
    }
}

private struct ServiceEditor: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var ui: UIState
    @State private var draft: ServiceConfig
    @State private var ports: String
    @State private var environment: String
    @State private var confirmingDelete = false
    @State private var saved = false

    init(service: ServiceConfig) {
        _draft = State(initialValue: service)
        _ports = State(initialValue: service.ports.map(String.init).joined(separator: ", "))
        _environment = State(initialValue: service.env.keys.sorted().map { "\($0)=\(service.env[$0] ?? "")" }.joined(separator: "\n"))
    }

    private var exists: Bool { model.services.contains { $0.id == draft.id } }
    private var busy: Bool { model.busy.contains(draft.id.uuidString) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(exists ? "Edit service" : "New service") {
                    TextField("Name", text: $draft.name)
                    LabeledContent("Group") {
                        HStack(spacing: 4) {
                            TextField("Ungrouped", text: $draft.group)
                            Menu {
                                Button("Ungrouped") { draft.group = "" }
                                ForEach(model.knownGroups, id: \.self) { group in
                                    Button(group) { draft.group = group }
                                }
                            } label: { Image(systemName: "chevron.down") }
                            .menuStyle(.borderlessButton).fixedSize().help("Choose an existing group")
                        }
                    }
                    Picker("Kind", selection: $draft.kind) {
                        Text("Command").tag(ServiceKind.command)
                        Text("Docker Compose").tag(ServiceKind.compose)
                    }
                    LabeledContent("Folder") {
                        HStack {
                            TextField("~/Projects/my-app", text: $draft.directory)
                            Button("Choose…") {
                                if let url = UIActions.chooseFolder(startingAt: draft.directory) { draft.directory = url.path }
                            }
                        }
                    }
                    TextField(draft.kind == .command ? "Command" : "Extra compose args", text: $draft.command, axis: .vertical)
                        .font(.system(.body, design: .monospaced)).lineLimit(2...4)
                    TextField("Ports", text: $ports, prompt: Text("5173, 8000"))
                        .font(.system(.body, design: .monospaced))
                    Text(draft.kind == .command ? "Commands run in /bin/zsh -lc inside this folder." :
                         "KPORT runs docker compose with these optional arguments, then up -d or down.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Environment · key=value per line") {
                    TextEditor(text: $environment)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 85, idealHeight: 110)
                        .accessibilityLabel("Environment variables, key=value per line")
                    if draft.kind == .compose {
                        Text("Per-service environment overrides currently apply to command services only. For Compose, use the project's .env file.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let validationError {
                    Text(validationError).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if exists {
                        Button("Delete…", role: .destructive) { confirmingDelete = true }.disabled(busy)
                    }
                    Spacer()
                    if saved { Label("Saved", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent).keyboardShortcut("s", modifiers: .command)
                        .disabled(validationError != nil || busy)
                }
            }
            .padding(14)
        }
        .onChange(of: draft) { _, _ in saved = false }
        .onChange(of: ports) { _, _ in saved = false }
        .onChange(of: environment) { _, _ in saved = false }
        .alert("Delete \(draft.name)?", isPresented: $confirmingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                model.delete(draft)
                ui.editorDraft = nil
            }
        } message: {
            Text("The registry entry will be removed and any process KPORT started for it will be stopped.")
        }
    }

    private var parsedPorts: [Int]? {
        if ports.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        var result: [Int] = []
        for field in ports.split(separator: ",", omittingEmptySubsequences: false) {
            guard let port = Int(field.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(port) else { return nil }
            if !result.contains(port) { result.append(port) }
        }
        return result
    }

    private var parsedEnvironment: [String: String]? {
        var result: [String: String] = [:]
        for line in environment.components(separatedBy: .newlines) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard let equals = line.firstIndex(of: "=") else { return nil }
            let key = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
            guard key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else { return nil }
            result[key] = String(line[line.index(after: equals)...])
        }
        return result
    }

    private var validationError: String? {
        if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a service name." }
        var isDirectory: ObjCBool = false
        if !draft.expandedDirectory.hasPrefix("/") ||
            !FileManager.default.fileExists(atPath: draft.expandedDirectory, isDirectory: &isDirectory) || !isDirectory.boolValue {
            return "Choose an existing folder, using an absolute path or ~."
        }
        if draft.kind == .command && draft.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a command to run."
        }
        if parsedPorts == nil { return "Ports must be comma-separated integers between 1 and 65535." }
        if parsedEnvironment == nil { return "Use KEY=value on each environment line; keys can contain letters, numbers and underscores." }
        return nil
    }

    private func save() {
        guard validationError == nil, let parsedPorts, let parsedEnvironment else { return }
        var config = draft
        config.name = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        config.group = config.group.trimmingCharacters(in: .whitespacesAndNewlines)
        config.ports = parsedPorts
        config.env = parsedEnvironment
        model.save(config)
        saved = model.services.contains(config)
    }
}

private struct DetectionRequest: Identifiable {
    let id = UUID()
    let folder: URL
    let suggestions: [ServiceSuggestion]
}

private struct DetectionSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var ui: UIState
    @Environment(\.dismiss) private var dismiss
    let request: DetectionRequest
    @State private var selected: Set<Int>
    @State private var group: String
    @State private var configs: [ServiceConfig]

    init(request: DetectionRequest) {
        self.request = request
        _selected = State(initialValue: Set(request.suggestions.indices))
        _group = State(initialValue: request.folder.lastPathComponent)
        _configs = State(initialValue: request.suggestions.map { $0.toConfig(group: request.folder.lastPathComponent) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Detected services").font(.title2.bold())
            Text(request.folder.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            TextField("Group", text: $group)
            if request.suggestions.isEmpty {
                ContentUnavailableView("No services detected", systemImage: "folder.badge.questionmark",
                                       description: Text("Try a folder with package.json, pyproject.toml, Cargo.toml or a Compose file, or add a service manually."))
            } else {
                List(request.suggestions.indices, id: \.self) { index in
                    let suggestion = request.suggestions[index]
                    Toggle(isOn: Binding(get: { selected.contains(index) }, set: {
                        if $0 { selected.insert(index) } else { selected.remove(index) }
                    })) {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(suggestion.name, systemImage: suggestion.kind == .command ? "terminal" : "shippingbox")
                            Text(suggestion.source).font(.caption).foregroundStyle(.secondary)
                            Text(suggestion.command.isEmpty ? "docker compose up -d" : suggestion.command)
                                .font(.system(.caption, design: .monospaced)).lineLimit(2)
                            PortChips(ports: suggestion.ports)
                        }
                        .padding(.vertical, 4)
                    }
                    .toggleStyle(.checkbox)
                }
            }
            if let error = model.lastError { ErrorBanner(message: error) { model.lastError = nil } }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add selected (\(selected.count))", action: addSelected)
                    .buttonStyle(.borderedProminent).disabled(selected.isEmpty).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 530, height: 470)
    }

    private func addSelected() {
        var lastSaved: ServiceConfig?
        for index in selected.sorted() {
            var config = configs[index]
            config.group = group.trimmingCharacters(in: .whitespacesAndNewlines)
            model.save(config)
            guard model.services.contains(config) else { return }
            lastSaved = config
        }
        if let lastSaved { ui.edit(lastSaved) }
        dismiss()
    }
}
