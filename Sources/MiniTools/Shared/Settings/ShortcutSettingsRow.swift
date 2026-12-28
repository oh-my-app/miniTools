import SwiftUI

struct ShortcutSettingsRow: View {
    @ObservedObject var shortcuts: ShortcutRegistry
    let target: ShortcutTarget
    let title: String
    let subtitle: String

    var body: some View {
        LabeledContent {
            ShortcutRecorderView(shortcut: shortcuts.configured(target)) { shortcut in
                shortcuts.update(shortcut, for: target)
            }
            .frame(width: 190, height: 28)
        } label: {
            SettingsLabel(title: title, subtitle: subtitle, error: shortcuts.errors[target])
        }
    }
}

struct SettingsLabel: View {
    let title: String
    let subtitle: String
    var error: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }
        }
    }
}
