import AVKit
import UIKit

/// The running app's log in a Picture in Picture window, to watch it while the app is on screen. It's a video of
/// text: iOS lets little else float over another app.
@MainActor
final class AppLogWindow: NSObject {
    static let shared = AppLogWindow()

    private static let size = CGSize(width: 640, height: 400)
    private static let font = UIFont.monospacedSystemFont(ofSize: 19, weight: .regular)

    private let layer = AVSampleBufferDisplayLayer()
    private var host: UIView?
    private var controller: AVPictureInPictureController?
    private var lines: [String] = []
    private var ticking: Task<Void, Never>?
    /// Why the window didn't open, when it didn't.
    private(set) var failure: String?

    /// Gets the window ready. It has to be done while EXCode is still in front.
    func start(title: String) async -> Bool {
        stop()
        failure = "This device can’t show one right now."
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first
        else { return false }
        lines = [title]
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)

        // iOS only floats a video that is on screen, so it starts as a small one in the corner.
        let host = UIView(frame: CGRect(x: window.bounds.maxX - 256, y: window.bounds.maxY - 176, width: 240, height: 150))
        host.isUserInteractionEnabled = false
        layer.frame = host.bounds
        layer.videoGravity = .resizeAspect
        host.layer.addSublayer(layer)
        window.addSubview(host)
        self.host = host

        let controller = AVPictureInPictureController(
            contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
        controller.requiresLinearPlayback = true
        controller.delegate = self
        // And floats it when the app being run comes in front.
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        self.controller = controller
        draw()
        // New lines show at the next redraw, so a flood of them costs no more than one.
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.draw()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(cameBack),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)

        for _ in 0..<30 where !controller.isPictureInPicturePossible {
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Without a tap just before, iOS may ignore this. The small video then floats by itself as the app comes up.
        controller.startPictureInPicture()
        return true
    }

    var isOpen: Bool { controller != nil }

    func show(_ line: String) {
        guard controller != nil else { return }
        lines.append(line)
        if lines.count > 100 { lines.removeFirst(lines.count - 100) }
    }

    func replaceLast(_ line: String) {
        if !lines.isEmpty { lines[lines.count - 1] = line }
    }

    func stop() {
        guard controller != nil else { return }
        NotificationCenter.default.removeObserver(self)
        ticking?.cancel()
        controller?.stopPictureInPicture()
        controller = nil
        if #available(iOS 17, *) { layer.sampleBufferRenderer.flush() } else { layer.flush() }
        layer.removeFromSuperlayer()
        host?.removeFromSuperview()
        host = nil
        // Not while silent audio is what keeps EXCode running.
        if !SilentAudio.shared.isPlaying {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// The Console has the whole log, so the window goes once EXCode is in front again.
    @objc private func cameBack() {
        stop()
    }

    /// Draws the latest lines, newest at the bottom, as the next frame.
    private func draw() {
        let renderer: any AVQueuedSampleBufferRendering
        if #available(iOS 17, *) {
            if layer.sampleBufferRenderer.status == .failed { layer.sampleBufferRenderer.flush() }
            renderer = layer.sampleBufferRenderer
        } else {
            if layer.status == .failed { layer.flush() }
            renderer = layer
        }
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                          kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(nil, Int(Self.size.width), Int(Self.size.height), kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: Int(Self.size.width), height: Int(Self.size.height),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) {
            context.translateBy(x: 0, y: Self.size.height)
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            UIColor.black.setFill()
            UIRectFill(CGRect(origin: .zero, size: Self.size))
            var bottom = Self.size.height - 12
            for line in lines.reversed() where bottom > 0 {
                let text = NSAttributedString(string: line, attributes: [
                    .font: Self.font,
                    .foregroundColor: line.hasPrefix("error:") ? UIColor.systemRed : .white,
                ])
                let width = Self.size.width - 24
                let height = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                               options: .usesLineFragmentOrigin, context: nil).height.rounded(.up)
                bottom -= height
                text.draw(with: CGRect(x: 12, y: bottom, width: width, height: height),
                          options: .usesLineFragmentOrigin, context: nil)
                bottom -= 4
            }
            UIGraphicsPopContext()
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        renderer.enqueue(sample)
    }
}

extension AppLogWindow: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: any Error) {
        let reason = error.localizedDescription
        Task { @MainActor in failure = reason }
    }
}

/// A live picture: nothing to pause or wind.
extension AppLogWindow: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping @Sendable () -> Void) {
        completionHandler()
    }
}
