import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

/// A screenshot of one window for the agent, as JPEG with the long edge at most 1568 px.
/// Captures that window alone, so Pill's own pill and cursor can never be in it.
enum WindowGrab {
    /// Blocks the calling (background) thread for at most 3 seconds.
    static func jpeg(pid: pid_t, frame: CGRect) -> Data? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task {
            box.data = try? await capture(pid: pid, frame: frame)
            done.signal()
        }
        return done.wait(timeout: .now() + 3) == .success ? box.data : nil
    }

    private final class Box: @unchecked Sendable { var data: Data? }

    private static func capture(pid: pid_t, frame: CGRect) async throws -> Data? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        // The app's window whose frame best matches the one Accessibility reported.
        let candidates = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
        guard let window = candidates.min(by: { distance($0.frame, frame) < distance($1.frame, frame) }) else { return nil }
        let scale = min(2, 1568 / max(window.frame.width, window.frame.height))
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }
}
