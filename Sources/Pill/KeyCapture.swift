import AppKit
import ApplicationServices
import CoreGraphics

/// Borrows keystrokes for the pill without making it the key window, so the app you're in
/// keeps its focus, caret and menu bar. A session event tap sees each key-down first; keys the
/// pill handles are swallowed, everything else reaches your app untouched. Runs only while the
/// pill is open and typing; needs the Accessibility permission.
final class KeyCapture {
    /// Return true when the pill handled the key (swallow it), false to let it through.
    var onKeyDown: ((NSEvent) -> Bool)?

    private(set) var isRunning = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's "allow Accessibility" prompt.
    static func requestTrust() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    /// Must be called on the main thread. Returns false if the tap can't be created.
    @discardableResult
    func start() -> Bool {
        guard !isRunning, Self.isTrusted else { return isRunning }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: keyCaptureCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        isRunning = true
        return true
    }

    /// Safe to call from inside the tap callback (Esc closes the pill): the tap stops passing
    /// events at once, and is torn down after the callback returns.
    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        let source = self.source
        self.tap = nil
        self.source = nil
        isRunning = false
        DispatchQueue.main.async {
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            CFMachPortInvalidate(tap)
        }
    }

    fileprivate func dispatch(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown,
              let raw = NSEvent(cgEvent: event),
              let key = Self.keyEvent(from: raw),
              onKeyDown?(key) == true else {
            return Unmanaged.passUnretained(event)
        }
        return nil
    }

    /// `NSEvent(cgEvent:)` handed straight to a non-key text view loses Space, Delete and the
    /// arrows; a key event rebuilt from its fields works.
    private static func keyEvent(from raw: NSEvent) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: raw.modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: raw.characters ?? "",
            charactersIgnoringModifiers: raw.charactersIgnoringModifiers ?? raw.characters ?? "",
            isARepeat: raw.isARepeat,
            keyCode: raw.keyCode
        )
    }
}

private func keyCaptureCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return Unmanaged<KeyCapture>.fromOpaque(userInfo).takeUnretainedValue()
        .dispatch(type: type, event: event)
}

/// Modifiers of the key being routed to the pill. Inside an event tap `NSApp.currentEvent`
/// isn't that key, so Shift+Enter reads its modifiers from here.
enum KeyRouting {
    static var modifiers: NSEvent.ModifierFlags = []
}
