import SwiftUI

/// Shared look for MacBox: one set of colors, badges, chips, cards and notices,
/// so every screen feels like the same app.
enum Theme {
    static let accent = Color(red: 0.23, green: 0.36, blue: 0.95)
    static let corner: CGFloat = 12

    static func color(for state: VMState) -> Color {
        switch state {
        case .running: return .green
        case .starting, .stopping: return .orange
        case .error: return .red
        case .stopped: return .secondary
        }
    }
}

/// Rounded-square icon for a box, tinted by whether it is on.
struct BoxIcon: View {
    var state: VMState
    var size: CGFloat = 30

    var body: some View {
        let on = state == .running
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: on ? [Color(red: 0.30, green: 0.78, blue: 0.52), Color(red: 0.10, green: 0.58, blue: 0.40)]
                                             : [Color(red: 0.42, green: 0.55, blue: 1.0), Theme.accent],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .shadow(color: .black.opacity(0.12), radius: size * 0.08, y: size * 0.04)
    }
}

/// "● On" style badge.
struct StatusPill: View {
    var state: VMState

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.color(for: state)).frame(width: 7, height: 7)
            Text(statusText(state)).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Theme.color(for: state).opacity(0.14), in: Capsule())
        .foregroundStyle(state == .stopped ? Color.secondary : Theme.color(for: state))
    }
}

/// Small rounded label with an icon, e.g. "Internet off".
struct Chip: View {
    var icon: String
    var text: String
    var tint: Color = .secondary

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(tint.opacity(0.12), in: Capsule())
            .foregroundStyle(tint == .secondary ? Color.secondary : tint)
    }
}

/// The protections a box has, as chips.
struct BoxChips: View {
    var sandbox: SandboxConfig

    var body: some View {
        HStack(spacing: 6) {
            if !sandbox.networkEnabled {
                Chip(icon: "wifi.slash", text: "Internet off", tint: .green)
            } else if sandbox.useVPN == true {
                Chip(icon: "lock.shield", text: "VPN only", tint: .green)
            } else {
                Chip(icon: "globe", text: "Internet on", tint: .orange)
            }
            if sandbox.hasSharedFolder {
                Chip(icon: "folder", text: URL(fileURLWithPath: sandbox.projectPath).lastPathComponent
                     + (sandbox.projectReadOnly ? " (read-only)" : ""), tint: .orange)
            } else {
                Chip(icon: "folder.badge.minus", text: "No files shared", tint: .green)
            }
            if sandbox.microphone == true { Chip(icon: "mic", text: "Microphone on", tint: .orange) }
            if sandbox.clipboard == true { Chip(icon: "doc.on.clipboard", text: "Clipboard shared", tint: .orange) }
            if sandbox.allowAdmin == true { Chip(icon: "person.badge.key", text: "Admin on", tint: .orange) }
        }
    }
}

/// A rounded card with a subtle border.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).stroke(Color.primary.opacity(0.08)))
    }
}

/// One style for every notice (info, progress, success, warning, problem).
struct Notice<Extra: View>: View {
    enum Kind { case info, success, warning, problem }
    var kind: Kind
    var icon: String
    var title: String
    var message: String? = nil
    @ViewBuilder var extra: Extra

    private var tint: Color {
        switch kind {
        case .info: return Theme.accent
        case .success: return .green
        case .warning: return .orange
        case .problem: return .red
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(tint).frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.callout.weight(.semibold))
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                extra
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(tint.opacity(0.25)))
    }
}

extension Notice where Extra == EmptyView {
    init(kind: Kind, icon: String, title: String, message: String? = nil) {
        self.init(kind: kind, icon: icon, title: title, message: message) { EmptyView() }
    }
}

/// Feature tile used on the welcome screens.
struct FeatureTile: View {
    var icon: String
    var title: String
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 40, height: 40)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(title).font(.headline)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).stroke(Color.primary.opacity(0.08)))
    }
}

/// Large, friendly primary button.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .foregroundStyle(.white)
            .shadow(color: Theme.accent.opacity(0.3), radius: 6, y: 3)
    }
}
