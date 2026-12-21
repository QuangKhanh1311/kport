import KPortCore
import SwiftUI

struct IconButton: View {
    let title: String
    let symbol: String
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .frame(width: 20, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
    }
}

struct PortChips: View {
    let ports: [Int]
    var live: [Int] = []

    var body: some View {
        ViewThatFits(in: .horizontal) {
            chips(ports)
            HStack(spacing: 3) {
                chips(Array(ports.prefix(2)))
                if ports.count > 2 {
                    Text("+\(ports.count - 2)").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .help(ports.map { ":\($0)" }.joined(separator: ", "))
    }

    private func chips(_ values: [Int]) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(Set(values)).sorted(), id: \.self) { port in
                Text(":\(port)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(live.contains(port) ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(live.contains(port) ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.1),
                                in: RoundedRectangle(cornerRadius: 4))
            }
        }
    }
}

struct StatusDot: View {
    let status: ServiceStatus

    var body: some View {
        Group {
            switch status {
            case .starting, .stopping:
                ProgressView().controlSize(.mini).tint(.yellow)
                    .background(Circle().strokeBorder(.yellow.opacity(0.8), lineWidth: 1))
            default:
                Circle().fill(color).frame(width: 7, height: 7)
            }
        }
        .frame(width: 12, height: 14)
        .help(description)
        .accessibilityLabel(description)
    }

    private var color: Color {
        switch status {
        case .running: return .green
        case .starting, .stopping: return .yellow
        case .stopped: return .gray
        case .crashed: return .red
        }
    }

    private var description: String {
        switch status {
        case .running: return "Running"
        case .starting: return "Starting"
        case .stopping: return "Stopping"
        case .stopped: return "Stopped"
        case let .crashed(code): return "Crashed (exit \(code))"
        }
    }
}

struct HoverRow: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(hovering ? Color.primary.opacity(0.055) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .onHover { hovering = $0 }
    }
}

struct ErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            IconButton(title: "Dismiss error", symbol: "xmark", action: dismiss)
        }
        .padding(8)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct ConfirmationCard: View {
    let title: String
    let message: String
    let actionTitle: String
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout.bold())
            ScrollView {
                Text(message).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 90)
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                Button(actionTitle, role: .destructive, action: confirm)
                    .buttonStyle(.borderedProminent).tint(.red)
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
