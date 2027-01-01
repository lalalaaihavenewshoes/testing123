import AVFoundation
import SwiftUI
import UIKit

/// Draws captions (CPU only, so it works in the background) into an AVSampleBufferDisplayLayer.
@MainActor
final class CaptionRenderer {
    let displayLayer = AVSampleBufferDisplayLayer()
    var onTick: (() -> Void)?

    private let size = CGSize(width: 1280, height: 400)
    private var frame: CVPixelBuffer?
    private var loop: Task<Void, Never>?
    private var original = ""
    private var translation = ""
    private var mode = DisplayMode.bilingual

    init() {
        displayLayer.videoGravity = .resizeAspect
    }

    /// Re-sends the last frame regularly so PiP always has content.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.enqueue()
                self?.onTick?()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func update(original: String, translation: String, mode: DisplayMode) {
        self.original = original
        self.translation = translation
        self.mode = mode
        frame = draw()
        enqueue()
    }

    private func draw() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height),
                            kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        guard let buffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                                      width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: bitmapInfo) else { return nil }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        UIColor.black.setFill()
        context.fill(CGRect(origin: .zero, size: size))

        var lines: [(String, UIColor, CGFloat)] = []
        let source = String(original.suffix(80))
        let target = String(translation.suffix(160))
        if original.isEmpty {
            lines = [("Waiting for speech…", .lightGray, 52)]
        } else {
            if mode != .translated { lines.append((source, .lightGray, mode == .original ? 68 : 46)) }
            if mode != .original { lines.append((target.isEmpty ? "…" : target, .white, 60)) }
        }

        let width = size.width - 48
        var scale: CGFloat = 1
        var blocks: [(NSAttributedString, CGFloat)] = []
        repeat {
            blocks = lines.map { line in
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                let string = NSAttributedString(string: line.0, attributes: [
                    .font: UIFont.systemFont(ofSize: line.2 * scale, weight: .semibold),
                    .foregroundColor: line.1,
                    .paragraphStyle: style
                ])
                let height = string.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                 options: .usesLineFragmentOrigin, context: nil).height
                return (string, ceil(height))
            }
            scale -= 0.08
        } while blocks.reduce(0, { $0 + $1.1 }) > size.height - 24 && scale > 0.4

        var y = max((size.height - blocks.reduce(0) { $0 + $1.1 }) / 2, 0)
        for (string, height) in blocks {
            string.draw(with: CGRect(x: 24, y: y, width: width, height: height),
                        options: .usesLineFragmentOrigin, context: nil)
            y += height
        }
        return buffer
    }

    private func enqueue() {
        guard let frame else { return }
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: frame,
                                                     formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: frame,
                                                 formatDescription: format, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        renderer.enqueue(sample)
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
