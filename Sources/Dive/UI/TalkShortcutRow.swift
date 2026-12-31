import DiveCore
import SwiftUI

/// "Talk shortcut" on the Listening page: the current one, Record, ready-made choices and Reset.
struct TalkShortcutSection: View {
    @ObservedObject var talk: TalkKey

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SettingsSection("Talk shortcut", footer: talk.recording ? "If nothing happens when you press them, macOS or another app already uses those keys." : talk.shortcut.note) {
                if talk.recording {
                    SettingRow("Press the keys you want", symbol: "record.circle", tint: .red,
                               detail: "A key with modifiers, such as Control+Space, an F-key, or one right modifier alone. Escape cancels.") {
                        HStack(spacing: Space.m) {
                            Keycap(talk.held.isEmpty ? "…" : talk.held + "…", wide: true)
                            Button("Cancel") { talk.cancel() }
                        }.fixedSize()
                    }
                } else {
                    SettingRow("Talk shortcut", symbol: "keyboard.fill", tint: .dive, detail: "Hold it and speak, let go to send. Tap it twice for hands-free.") {
                        HStack(spacing: Space.m) {
                            Keycap(talk.shortcut.shown, wide: true).accessibilityLabel(talk.shortcut.shownName)
                            Button("Record") { talk.record() }.accessibilityHint("Then press the keys you want")
                        }.fixedSize()
                    }
                }
                RowDivider()
                SettingRow("Ready-made shortcuts", symbol: "list.bullet", tint: .gray) {
                    if !talk.chosen.matches(.standard) || !talk.shortcut.matches(.standard) {
                        Button("Reset") { talk.choose(.standard) }.accessibilityHint("Goes back to right Option")
                    }
                    Menu("Choose") {
                        ForEach(TalkShortcut.singles, id: \.self, content: choice)
                        Divider()
                        ForEach(TalkShortcut.combinations, id: \.self, content: choice)
                        Divider()
                        Menu("Function keys") { ForEach(TalkShortcut.functions, id: \.self, content: choice) }
                    }
                    .fixedSize()
                }
            }
            if let problem = talk.problem { Notice(text: problem) }
        }
        // Without this a detail of two lines is squeezed into a row for one.
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { talk.cancel() }
    }

    private func choice(_ s: TalkShortcut) -> some View {
        Button { talk.choose(s) } label: {
            let name = s.shownName, title = name.prefix(1).uppercased() + name.dropFirst()
            if s.matches(talk.shortcut) { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}
