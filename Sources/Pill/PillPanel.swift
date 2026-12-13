import AppKit

/// Borderless, non-activating, always-on-top panel that hosts the pill.
final class PillPanel: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 54),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false                  // the pill draws its own shadow
        ignoresMouseEvents = true          // follows the cursor; clicks pass through
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none          // SwiftUI animates open/close
        appearance = NSAppearance(named: .darkAqua)
        // All Spaces, over full-screen apps, out of Mission Control and Cmd+Tab.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    // Lets the panel take keystrokes without activating the app,
    // so the app underneath keeps its active state.
    var allowsKey = true                    // false in self-test so it never takes your keyboard
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    // Allow the canvas to extend past screen edges (only the pill must stay on screen).
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    func apply(hideFromCapture: Bool, aboveEverything: Bool) {
        // .none asks the compositor to leave this window out of screenshots / screen shares.
        sharingType = hideFromCapture ? .none : .readOnly
        level = aboveEverything ? .screenSaver : .floating
    }
}
