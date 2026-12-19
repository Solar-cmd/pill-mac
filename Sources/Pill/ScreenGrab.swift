import AppKit
import CoreGraphics
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Captures the display under the mouse (Pill's own window excluded), scaled so the
/// long edge is at most 1568 px (Claude's native image size), as JPEG.
enum ScreenGrab {
    enum Failure: Error { case noPermission, noDisplay, encode }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func capture() async throws -> Data {
        guard hasPermission else { throw Failure.noPermission }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screen = NSScreen.containing(NSEvent.mouseLocation)
        let wantedID = screen?.displayID
        guard let display = content.displays.first(where: { $0.displayID == wantedID }) ?? content.displays.first
        else { throw Failure.noDisplay }

        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])

        let backing = screen?.backingScaleFactor ?? 2
        let pxW = CGFloat(display.width) * backing, pxH = CGFloat(display.height) * backing
        let scale = min(1, 1568 / max(pxW, pxH))
        let config = SCStreamConfiguration()
        config.width = Int(pxW * scale)
        config.height = Int(pxH * scale)
        config.showsCursor = true

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.encode }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure.encode }
        return data as Data
    }
}

extension NSScreen {
    /// The screen containing a point (global, bottom-left origin), or the main screen.
    static func containing(_ point: NSPoint) -> NSScreen? { screens.first { $0.frame.contains(point) } ?? main }

    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}
