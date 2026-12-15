import AppKit
import AVFoundation
import ScreenCaptureKit

/// Developer tool (--demorun ... --record <file.mov>): films the demo window for a video.
/// Only Pill's own windows are captured (the demo and Claude's cursor), cropped to the demo
/// window, so nothing else on the screen is ever recorded.
final class DemoRecorder: NSObject, SCStreamOutput, @unchecked Sendable {
    private let queue = DispatchQueue(label: "pill.demo-recorder")
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var started = false
    private var frames = 0

    @MainActor
    func start(window: NSWindow, to url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screen = window.screen ?? NSScreen.main!
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
        else { throw ScreenGrab.Failure.noDisplay }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, including: me, exceptingWindows: [])

        // The window's frame in the display's top-left point space.
        let f = window.frame, s = screen.frame
        let rect = CGRect(x: f.minX - s.minX, y: s.maxY - f.maxY, width: f.width, height: f.height)
        let scale = screen.backingScaleFactor
        let w = Int(rect.width * scale) / 2 * 2, h = Int(rect.height * scale) / 2 * 2
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = w
        config.height = h
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = false
        config.backgroundColor = .black

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        writer.startWriting()
        self.writer = writer
        self.input = input

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid, let input,
              let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete
        else { return }
        if !started { writer?.startSession(atSourceTime: buffer.presentationTimeStamp); started = true }
        if input.isReadyForMoreMediaData { input.append(buffer) }
        frames += 1
    }

    /// Stops and calls done once the file is written.
    @MainActor
    func stop(then done: @escaping @MainActor () -> Void) {
        let stream = self.stream
        Task { @MainActor in
            try? await stream?.stopCapture()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                queue.async {
                    print("DEMORECORD stopping frames=\(self.frames) status=\(self.writer?.status.rawValue ?? -1) error=\(String(describing: self.writer?.error))")
                    guard let writer = self.writer, self.started else { return c.resume() }
                    self.input?.markAsFinished()
                    writer.finishWriting { print("DEMORECORD written status=\(writer.status.rawValue) error=\(String(describing: writer.error))"); c.resume() }
                }
            }
            done()
        }
    }
}
