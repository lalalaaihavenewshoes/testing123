import AVFoundation
import SwiftUI
import UIKit

struct CaptionRow: Equatable {
    let text: String
    let isPrimary: Bool
}

/// Draws captions (CPU only, so it works in the background) into an AVSampleBufferDisplayLayer.
@MainActor
final class CaptionRenderer {
    let displayLayer = AVSampleBufferDisplayLayer()
    var onTick: (() -> Void)?

    private let size = CGSize(width: 1280, height: 400)
    private var frame: CVPixelBuffer?
    private var loop: Task<Void, Never>?
    private var rows: [CaptionRow] = []

    init() {
        displayLayer.videoGravity = .resizeAspect
    }

    /// The tick only checks state; a frame is sent when the text changes or the layer was reset.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                if let self {
                    if self.displayLayer.sampleBufferRenderer.requiresFlushToResumeDecoding
                        || self.displayLayer.sampleBufferRenderer.status == .failed {
                        self.enqueue()
                    }
                    self.onTick?()
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func update(_ newRows: [CaptionRow]) {
        guard frame == nil || newRows != rows else { return }
        rows = newRows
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

        let content = rows.isEmpty
            ? [(text: "Waiting for speech…", color: UIColor.lightGray, size: CGFloat(52))]
            : rows.map { (text: $0.text,
                          color: $0.isPrimary ? UIColor.white : UIColor.lightGray,
                          size: CGFloat($0.isPrimary ? 64 : 48)) }

        // Wide margins clear the rounded corners of the PiP window.
        let width = size.width - 96
        var scale: CGFloat = 1
        var blocks: [(NSAttributedString, CGFloat)] = []
        var fits = false
        repeat {
            fits = true
            blocks = content.map { row in
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                style.lineBreakMode = .byWordWrapping
                let font = UIFont.systemFont(ofSize: row.size * scale, weight: .semibold)
                let string = NSAttributedString(string: row.text, attributes: [
                    .font: font, .foregroundColor: row.color, .paragraphStyle: style
                ])
                let height = ceil(string.boundingRect(
                    with: CGSize(width: width, height: .greatestFiniteMagnitude),
                    options: .usesLineFragmentOrigin, context: nil).height)
                if height > font.lineHeight * 2.5 { fits = false }   // at most two lines each
                return (string, height)
            }
            if blocks.reduce(0, { $0 + $1.1 }) > size.height - 32 { fits = false }
            scale -= 0.06
        } while !fits && scale > 0.35

        var y = max((size.height - blocks.reduce(0) { $0 + $1.1 }) / 2, 0)
        for (string, height) in blocks {
            string.draw(with: CGRect(x: 48, y: y, width: width, height: height),
                        options: .usesLineFragmentOrigin, context: nil)
            y += height
        }
        return buffer
    }

    func enqueue() {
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
