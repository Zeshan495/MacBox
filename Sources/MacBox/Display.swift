import AppKit

/// Shared UI state: whether a box is shown full screen, like a real computer.
@MainActor
final class UIState: ObservableObject {
    @Published var immersive = false
}

/// Screen size and sharpness inside the box.
@MainActor
enum Display {
    /// How much the Linux desktop scales its text and windows. On a Retina Mac the box renders
    /// at full resolution with 2x scaling, so things are both sharp and the normal size.
    static func guestScale(_ s: SandboxConfig) -> Int {
        if let chosen = s.displayScale, chosen == 1 || chosen == 2 { return chosen }
        return (NSScreen.main?.backingScaleFactor ?? 1) >= 2 ? 2 : 1
    }

    /// The box's screen matches your Mac's screen, so full screen fills it exactly.
    static func scanoutSize(_ s: SandboxConfig) -> (width: Int, height: Int) {
        let points = NSScreen.main?.frame.size ?? CGSize(width: 1440, height: 900)
        let k = guestScale(s)
        return (max(1024, Int(points.width) * k), max(640, Int(points.height) * k))
    }

    /// Puts the MacBox window into (or out of) macOS full screen.
    static func setWindowFullScreen(_ on: Bool) {
        guard let w = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first else { return }
        if w.styleMask.contains(.fullScreen) != on { w.toggleFullScreen(nil) }
    }
}

/// App-wide shortcuts that must work even while the box's screen has the keyboard.
/// The box's screen grabs every key (so Linux gets Cmd-combinations), which means a view
/// never sees them. A local event monitor runs before any view, so these always work:
///   Ctrl+Cmd+F  leave or enter full screen
///   Cmd+V       paste (Mac clipboard if you just copied there, otherwise Linux's own paste)
@MainActor
enum KeyShortcuts {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased()
            let box = event.window?.firstResponder as? BoxScreenView
            let windowIsFullScreen = event.window?.styleMask.contains(.fullScreen) == true

            if flags == [.command, .control], key == "f", box != nil || windowIsFullScreen {
                NotificationCenter.default.post(name: BoxScreenView.toggleFullScreenNotification, object: nil)
                return nil
            }
            if (flags == .command || flags == [.command, .option]), key == "v", let box {
                return box.handlePaste(event) ? nil : event
            }
            return event
        }
    }
}
