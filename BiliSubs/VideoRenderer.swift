import AVFoundation
import SwiftUI
import UIKit

struct CaptionRow: Equatable {
    enum Role { case past, source, current }
    let text: String
    let role: Role
}

/// Draws captions (CPU only, so it works in the background) into an AVSampleBufferDisplayLayer.
@MainActor
final class CaptionRenderer {
    let displayLayer = AVSampleBufferDisplayLayer()
    var onTick: (() -> Void)?

    private let size = CGSize(width: 1280, height: 640)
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

        // Wide margins clear the rounded corners of the PiP window.
        let width = size.width - 96
        let margin: CGFloat = 20
        let spacing: CGFloat = 10

        func block(_ row: CaptionRow, scale: CGFloat) -> (string: NSAttributedString, height: CGFloat, lines: CGFloat) {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byWordWrapping
            let fontSize: CGFloat
            let color: UIColor
            switch row.role {
            case .past: (fontSize, color) = (38, UIColor(white: 0.55, alpha: 1))
            case .source: (fontSize, color) = (44, UIColor(white: 0.8, alpha: 1))
            case .current: (fontSize, color) = (60, .white)
            }
            let font = UIFont.systemFont(ofSize: fontSize * scale,
                                         weight: row.role == .past ? .regular : .semibold)
            let string = NSAttributedString(string: row.text, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: style
            ])
            let height = ceil(string.boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: .usesLineFragmentOrigin, context: nil).height)
            return (string, height, height / font.lineHeight)
        }

        // The current caption is laid out first and shrunk only if it would not fit.
        var current = rows.filter { $0.role != .past }
        if rows.isEmpty { current = [CaptionRow(text: "Waiting for speech…", role: .source)] }
        var scale: CGFloat = 1
        var blocks = current.map { block($0, scale: scale) }
        func totalHeight() -> CGFloat { blocks.reduce(0) { $0 + $1.height + spacing } }
        while scale > 0.35,
              totalHeight() > size.height - 2 * margin || blocks.contains(where: { $0.lines > 3.5 }) {
            scale -= 0.06
            blocks = current.map { block($0, scale: scale) }
        }

        // Finished captions fill the space above, newest first, while they fit.
        for row in rows.filter({ $0.role == .past }).reversed() {
            let past = block(row, scale: 1)
            guard totalHeight() + past.height + spacing <= size.height - 2 * margin else { break }
            blocks.insert(past, at: 0)
        }

        // Anchored to the bottom, so new captions push older ones upward.
        var y = max(size.height - margin - totalHeight(), 0)
        for item in blocks {
            item.string.draw(with: CGRect(x: 48, y: y, width: width, height: item.height),
                             options: .usesLineFragmentOrigin, context: nil)
            y += item.height + spacing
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
