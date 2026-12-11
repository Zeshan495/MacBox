import AppKit
import Virtualization

/// The box's screen. Inside the box, Cmd works like Ctrl (Cmd+C, Cmd+V, Cmd+Z ... like on a Mac).
/// Cmd+V pastes what you copied most recently:
///  - something you just copied on your Mac: typed into the box, key by key (one-way, the box
///    never reads your clipboard), unless two-way copy and paste is on, which handles it itself;
///  - otherwise: passed to Linux as a normal paste of what you copied inside the box.
/// Option+Cmd+V always types the Mac clipboard.
final class BoxScreenView: VZVirtualMachineView {
    static let typeClipboardNotification = Notification.Name("MacBoxTypeClipboard")
    static let toggleFullScreenNotification = Notification.Name("MacBoxToggleFullScreen")
    /// Longer clipboards are cut, so a huge accidental paste can't type for minutes.
    static let maxCharacters = 20_000

    /// Two-way copy and paste is on for this box (Linux and the Mac share the clipboard).
    var sharesClipboard = false
    /// The Mac clipboard version that was last pasted into a box (-1: none yet).
    private static var lastTypedChangeCount = -1

    private var typing: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        observer = NotificationCenter.default.addObserver(
            forName: Self.typeClipboardNotification, object: nil, queue: .main) { [weak self] note in
            let target = note.object as? VZVirtualMachine
            Task { @MainActor in
                guard let self, let target, target === self.virtualMachine else { return }
                self.typeClipboard()
            }
        }
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func isPaste(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return event.type == .keyDown && (flags == .command || flags == [.command, .option])
            && event.charactersIgnoringModifiers?.lowercased() == "v"
    }

    /// Decides what Cmd+V does. Returns true if MacBox handled it (typed the Mac clipboard);
    /// false means: pass it to Linux as a normal paste.
    func handlePaste(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.option) { typeClipboard(); return true }          // always the Mac clipboard
        if sharesClipboard { return false }                                   // Linux has the Mac clipboard already
        let current = NSPasteboard.general.changeCount
        if current != Self.lastTypedChangeCount, NSPasteboard.general.string(forType: .string) != nil {
            typeClipboard()                                                   // new copy on the Mac: paste that
            return true
        }
        return false                                                          // paste what was copied in the box
    }

    /// Ctrl+Cmd+F: leave or enter full screen (the usual Mac shortcut).
    private func isFullScreenToggle(_ event: NSEvent) -> Bool {
        event.type == .keyDown
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .control]
            && event.charactersIgnoringModifiers?.lowercased() == "f"
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isFullScreenToggle(event) {
            NotificationCenter.default.post(name: Self.toggleFullScreenNotification, object: virtualMachine)
            return true
        }
        if isPaste(event), handlePaste(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isFullScreenToggle(event) {
            NotificationCenter.default.post(name: Self.toggleFullScreenNotification, object: virtualMachine)
            return
        }
        if isPaste(event), handlePaste(event) { return }
        super.keyDown(with: event)
    }

    /// Types the Mac clipboard into the box, key by key (US keyboard layout).
    func typeClipboard() {
        guard typing == nil, var text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            NSSound.beep(); return
        }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        if text.count > Self.maxCharacters { text = String(text.prefix(Self.maxCharacters)) }
        Self.lastTypedChangeCount = NSPasteboard.general.changeCount
        window?.makeFirstResponder(self)
        // The user is still holding Cmd (and maybe Option): release them in the box first,
        // so letters arrive plain.
        sendFlags([], keyCode: 55)
        sendFlags([], keyCode: 58)

        let toType = text
        typing = Task { @MainActor [weak self] in
            for ch in toType {
                guard let self, !Task.isCancelled else { break }
                guard let key = USKeyboard.key(for: ch) else { continue }   // skip characters a US keyboard can't type
                if key.shift { self.sendFlags(.shift, keyCode: 56) }
                self.sendKey(key.code, characters: String(ch), shift: key.shift)
                if key.shift { self.sendFlags([], keyCode: 56) }
                try? await Task.sleep(nanoseconds: 4_000_000)
            }
            self?.typing = nil
        }
    }

    private func sendKey(_ code: UInt16, characters: String, shift: Bool) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: shift ? .shift : [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window?.windowNumber ?? 0, context: nil,
                                           characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: false, keyCode: code) else { continue }
            if type == .keyDown { super.keyDown(with: e) } else { super.keyUp(with: e) }
        }
    }

    private func sendFlags(_ flags: NSEvent.ModifierFlags, keyCode: UInt16) {
        guard let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window?.windowNumber ?? 0, context: nil,
                                       characters: "", charactersIgnoringModifiers: "",
                                       isARepeat: false, keyCode: keyCode) else { return }
        super.flagsChanged(with: e)
    }
}

/// Mac virtual key codes for a US keyboard, which is the layout inside the box.
enum USKeyboard {
    struct Key { let code: UInt16; let shift: Bool }

    private static let plain: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "\n": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
        "m": 46, ".": 47, "\t": 48, " ": 49, "`": 50,
    ]
    private static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/",
        "~": "`",
    ]

    static func key(for ch: Character) -> Key? {
        if let code = plain[ch] { return Key(code: code, shift: false) }
        if let base = shifted[ch], let code = plain[base] { return Key(code: code, shift: true) }
        if ch.isUppercase, let lower = ch.lowercased().first, let code = plain[lower] { return Key(code: code, shift: true) }
        return nil
    }
}
