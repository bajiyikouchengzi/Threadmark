import Carbon.HIToolbox
import SwiftUI

struct KeyCombination: Codable, Equatable {
    let key: UInt32
    let flags: UInt32
    let label: String
    static let storage = "quickSearchCombination"

    init?(code: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) {
        guard !modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
        let name = code == kVK_Space ? "Space" : characters?.uppercased() ?? ""
        guard code == kVK_Space || (name.count == 1 && (name.first?.isLetter == true || name.first?.isNumber == true)) else {
            return nil
        }
        var symbols = ""
        var mask: UInt32 = 0
        let keys: [(NSEvent.ModifierFlags, Int, String)] = [
            (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
            (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
        ]
        for (flag, carbon, symbol) in keys where modifiers.contains(flag) {
            symbols += symbol
            mask |= UInt32(carbon)
        }
        key = UInt32(code)
        flags = mask
        label = symbols + name
    }

    static var saved: Self? {
        guard let data = UserDefaults.standard.data(forKey: storage) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let onRecord: (KeyCombination) -> Void

    final class Recorder: NSButton {
        var onRecord: ((KeyCombination) -> Void)?
        private var recording = false
        override var acceptsFirstResponder: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard window?.makeFirstResponder(self) == true else { return }
            recording = true
            title = "按下组合键…"
        }

        override func resignFirstResponder() -> Bool {
            recording = false
            title = "录制快捷键"
            return super.resignFirstResponder()
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard recording else { return super.performKeyEquivalent(with: event) }
            keyDown(with: event)
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard recording else {
                super.keyDown(with: event)
                return
            }
            if event.keyCode == kVK_Escape {
                window?.makeFirstResponder(nil)
                return
            }
            guard let combo = KeyCombination(
                code: event.keyCode, modifiers: event.modifierFlags, characters: event.charactersIgnoringModifiers
            ) else {
                NSSound.beep()
                return
            }
            window?.makeFirstResponder(nil)
            onRecord?(combo)
        }
    }

    func makeNSView(context: Context) -> Recorder {
        let button = Recorder()
        button.title = "录制快捷键"
        button.bezelStyle = .rounded
        return button
    }

    func updateNSView(_ button: Recorder, context: Context) {
        button.onRecord = onRecord
    }
}
