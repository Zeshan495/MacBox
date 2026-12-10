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
