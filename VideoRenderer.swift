import AVFoundation
import SwiftUI
import UIKit

struct BurnedSubtitle: Equatable {
    let text: String
    let fontScale: CGFloat   // fraction of video height
    let position: CGPoint    // normalized centre within the video
}

/// Pulls decoded frames from the AVPlayerItem and feeds an AVSampleBufferDisplayLayer.
/// The system PiP window shows only this layer (never SwiftUI views), so while PiP is
/// active the subtitle is drawn into the frames themselves. Main thread only.
final class VideoRenderer {
    let displayLayer = AVSampleBufferDisplayLayer()
    var subtitleProvider: () -> BurnedSubtitle? = { nil }

    private let player: AVPlayer
    private var output: AVPlayerItemVideoOutput?
    private var lastFrame: CVPixelBuffer?
    private var lastSubtitle: BurnedSubtitle?
    private var needsRedraw = false
    private var timer: DispatchSourceTimer?
    private var timebase: CMTimebase?

    init(player: AVPlayer) {
        self.player = player
        displayLayer.videoGravity = .resizeAspect

        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                        sourceClock: CMClockGetHostTimeClock(),
                                        timebaseOut: &timebase)
        displayLayer.controlTimebase = timebase

        // A dispatch timer (unlike CADisplayLink) keeps firing while PiP runs in the background.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    deinit { timer?.cancel() }

    func attach(to item: AVPlayerItem) {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ])
        item.add(output)
        self.output = output
        lastFrame = nil
        displayLayer.sampleBufferRenderer.flush()
    }

    private func tick() {
        syncTimebase()
        guard let output else { return }

        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            needsRedraw = true
        }

        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: itemTime),
           let frame = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
            lastFrame = frame
            needsRedraw = true
        }

        let subtitle = subtitleProvider()
        if subtitle != lastSubtitle {
            lastSubtitle = subtitle
            needsRedraw = true
        }

        guard needsRedraw, let frame = lastFrame else { return }
        needsRedraw = false
        let image = subtitle.flatMap { burn($0, into: frame) } ?? frame
        enqueue(image, at: player.currentTime())
    }

    private func syncTimebase() {
        guard let timebase else { return }
        let now = player.currentTime()
        if now.isNumeric, abs(CMTimebaseGetTime(timebase).seconds - now.seconds) > 0.3 {
            CMTimebaseSetTime(timebase, time: now)
        }
        let rate = player.timeControlStatus == .playing ? Float64(player.rate) : 0
        if CMTimebaseGetRate(timebase) != rate {
            CMTimebaseSetRate(timebase, rate: rate)
        }
    }

    private func enqueue(_ pixelBuffer: CVPixelBuffer, at time: CMTime) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                     imageBuffer: pixelBuffer,
                                                     formatDescriptionOut: &format)
        guard let format else { return }

        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: time,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                 imageBuffer: pixelBuffer,
                                                 formatDescription: format,
                                                 sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let sample else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0),
                                           to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        displayLayer.sampleBufferRenderer.enqueue(sample)
    }

    /// CPU-only drawing on a copy of the frame (GPU work is not allowed in the background).
    private func burn(_ subtitle: BurnedSubtitle, into source: CVPixelBuffer) -> CVPixelBuffer? {
        guard !subtitle.text.isEmpty else { return nil }
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)

        var copy: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                            attributes as CFDictionary, &copy)
        guard let copy else { return nil }
        CVBufferPropagateAttachments(source, copy)

        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(copy, [])
        defer {
            CVPixelBufferUnlockBaseAddress(copy, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        guard let from = CVPixelBufferGetBaseAddress(source),
              let to = CVPixelBufferGetBaseAddress(copy) else { return nil }

        let fromStride = CVPixelBufferGetBytesPerRow(source)
        let toStride = CVPixelBufferGetBytesPerRow(copy)
        for row in 0..<height {
            memcpy(to + row * toStride, from + row * fromStride, min(fromStride, toStride))
        }

        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: to, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: toStride, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: bitmapInfo) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        let size = CGSize(width: width, height: height)
        let fontSize = subtitle.fontScale * size.height
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let text = NSAttributedString(string: subtitle.text, attributes: [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: style
        ])
        let bounds = text.boundingRect(with: CGSize(width: size.width * 0.9, height: size.height),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading],
                                       context: nil).integral
        let padding = fontSize * 0.3
        let boxSize = CGSize(width: bounds.width + padding * 2, height: bounds.height + padding * 2)
        let x = min(max(subtitle.position.x * size.width - boxSize.width / 2, 0),
                    max(size.width - boxSize.width, 0))
        let y = min(max(subtitle.position.y * size.height - boxSize.height / 2, 0),
                    max(size.height - boxSize.height, 0))
        let box = CGRect(origin: CGPoint(x: x, y: y), size: boxSize)

        UIColor.black.withAlphaComponent(0.65).setFill()
        UIBezierPath(roundedRect: box, cornerRadius: padding).fill()
        text.draw(with: box.insetBy(dx: padding, dy: padding),
                  options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return copy
    }
}

struct VideoSurface: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer

    final class HostView: UIView {
        var hosted: CALayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            hosted?.frame = bounds
        }
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.backgroundColor = .black
        view.layer.addSublayer(displayLayer)
        view.hosted = displayLayer
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {}
}
