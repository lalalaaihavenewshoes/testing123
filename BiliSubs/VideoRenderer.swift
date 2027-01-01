import AVFoundation
import SwiftUI
import UIKit

struct CaptionScene: Equatable {
    var items: [DisplayItem] = []
    var style = CaptionStyle.stacked
    var appearance = PiPAppearance()

    var size: CGSize {
        style == .ticker ? CGSize(width: 1280, height: 220) : CGSize(width: 1280, height: 640)
    }
}

/// The custom PiP background picture, kept on this device.
enum BackgroundImage {
    private static var url: URL { URL.applicationSupportDirectory.appending(path: "background.jpg") }

    static func load() -> UIImage? { UIImage(contentsOfFile: url.path) }

    static func save(_ data: Data) -> Bool {
        guard let image = UIImage(data: data) else { return false }
        let scale = min(1, 1600 / max(image.size.width, image.size.height, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory,
                                                 withIntermediateDirectories: true)
        return (try? jpeg.write(to: url, options: .atomic)) != nil
    }
}

/// Draws captions (CPU only, so it works in the background) into an AVSampleBufferDisplayLayer.
@MainActor
final class CaptionRenderer {
    let displayLayer = AVSampleBufferDisplayLayer()
    var onTick: (() -> Void)?

    private var frame: CVPixelBuffer?
    private var loop: Task<Void, Never>?
    private var animation: Task<Void, Never>?
    private var scene = CaptionScene()
    private var image = BackgroundImage.load()
    /// Karaoke: the newest words of the active line, and how far it still has to glide in.
    private var freshFrom = 0
    private var slide: CGFloat = 0

    init() {
        displayLayer.videoGravity = .resizeAspect
    }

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

    func reloadImage() { image = BackgroundImage.load() }

    /// A frame is drawn only when something changed.
    func update(_ newScene: CaptionScene) {
        guard frame == nil || newScene != scene else { return }
        let old = scene.items.last
        let new = newScene.items.last
        if old?.id == new?.id, let old, let new {
            if old.text != new.text { freshFrom = new.text.commonPrefix(with: old.text).count }
        } else {
            freshFrom = 0
        }
        let isNewLine = old != nil && old?.id != new?.id
        scene = newScene
        if isNewLine, scene.style == .karaoke {
            glide()
        } else {
            redraw()
        }
    }

    private func glide() {
        animation?.cancel()
        animation = Task { [weak self] in
            for step in 1...10 {
                guard let self, !Task.isCancelled else { return }
                let remaining = 1 - CGFloat(step) / 10
                self.slide = remaining * remaining * 110
                self.redraw()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func redraw() {
        frame = draw()
        enqueue()
    }

    private func draw() -> CVPixelBuffer? {
        let size = scene.size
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

        drawBackground(context, size)
        context.saveGState()
        context.clip(to: CGRect(origin: .zero, size: size).insetBy(dx: 24, dy: 12))
        if scene.style == .ticker { drawTicker(size) } else { drawRows(size) }
        context.restoreGState()
        return buffer
    }

    // MARK: - Background

    private func drawBackground(_ context: CGContext, _ size: CGSize) {
        let appearance = scene.appearance
        let whole = CGRect(origin: .zero, size: size)
        UIColor.black.setFill()
        context.fill(whole)

        let card = UIBezierPath(roundedRect: whole.insetBy(dx: 6, dy: 6),
                                cornerRadius: CGFloat(appearance.cornerRadius))
        context.saveGState()
        card.addClip()
        context.setAlpha(CGFloat(appearance.opacity))
        switch appearance.background {
        case .dark:
            UIColor(white: 0.08, alpha: 1).setFill()
            context.fill(whole)
        case .light:
            UIColor(white: 0.94, alpha: 1).setFill()
            context.fill(whole)
        case .aero:
            gradient(context, [UIColor(red: 0.02, green: 0.16, blue: 0.36, alpha: 1),
                               UIColor(red: 0.00, green: 0.46, blue: 0.58, alpha: 1),
                               UIColor(red: 0.30, green: 0.60, blue: 0.18, alpha: 1)],
                     from: .zero, to: CGPoint(x: size.width, y: size.height))
            gradient(context, [UIColor(white: 1, alpha: 0.30), UIColor(white: 1, alpha: 0.04)],
                     from: .zero, to: CGPoint(x: 0, y: size.height * 0.42))
        case .image:
            if let image, image.size.width > 0, image.size.height > 0 {
                let scale = max(size.width / image.size.width, size.height / image.size.height)
                let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                                      width: drawn.width, height: drawn.height),
                           blendMode: .normal, alpha: CGFloat(appearance.opacity))
                UIColor(white: 0, alpha: 0.35).setFill()
                UIRectFillUsingBlendMode(whole, .normal)
            }
        }
        context.restoreGState()

        if appearance.borderGlow {
            context.saveGState()
            context.setShadow(offset: .zero, blur: 14,
                              color: UIColor(red: 0.4, green: 0.95, blue: 1, alpha: 1).cgColor)
            UIColor(red: 0.7, green: 0.95, blue: 1, alpha: 0.8).setStroke()
            card.lineWidth = 3
            card.stroke()
            context.restoreGState()
        }
    }

    private func gradient(_ context: CGContext, _ colors: [UIColor], from: CGPoint, to: CGPoint) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: colors.map(\.cgColor) as CFArray, locations: nil) else { return }
        context.drawLinearGradient(gradient, start: from, end: to, options: [])
    }

    // MARK: - Text

    private enum Role { case past, source, current }

    private var isLight: Bool { scene.appearance.background == .light && scene.appearance.opacity > 0.5 }

    private func string(_ text: String, size: CGFloat, role: Role, fresh: Int = 0) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = scene.style == .log ? .left : .center
        style.lineBreakMode = .byWordWrapping
        let color: UIColor
        switch role {
        case .past: color = isLight ? UIColor(white: 0.35, alpha: 1) : UIColor(white: 1, alpha: 0.55)
        case .source: color = isLight ? UIColor(white: 0.2, alpha: 1) : UIColor(white: 1, alpha: 0.82)
        case .current: color = isLight ? .black : .white
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size, weight: role == .past ? .medium : .bold),
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        if scene.appearance.textShadow {
            let shadow = NSShadow()
            shadow.shadowColor = isLight ? UIColor.white : UIColor(white: 0, alpha: 0.9)
            shadow.shadowOffset = CGSize(width: 0, height: 2)
            shadow.shadowBlurRadius = 5
            attributes[.shadow] = shadow
        }
        if scene.appearance.textStroke {
            attributes[.strokeColor] = isLight ? UIColor.white : UIColor.black
            attributes[.strokeWidth] = -3.0   // negative: stroke and fill
        }
        let result = NSMutableAttributedString(string: text, attributes: attributes)
        if fresh > 0, fresh < text.count {
            let start = text.index(text.startIndex, offsetBy: fresh)
            let highlight = isLight ? UIColor(red: 0, green: 0.35, blue: 0.8, alpha: 1)
                                    : UIColor(red: 1, green: 0.9, blue: 0.3, alpha: 1)
            result.addAttribute(.foregroundColor, value: highlight, range: NSRange(start..., in: text))
        }
        return result
    }

    private func height(_ string: NSAttributedString, _ width: CGFloat) -> CGFloat {
        ceil(string.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                 options: .usesLineFragmentOrigin, context: nil).height)
    }

    /// One line per language, trimmed from the front so neither edge is clipped.
    private func drawTicker(_ size: CGSize) {
        guard let item = scene.items.last else {
            drawRows(size)
            return
        }
        let width = size.width - 128
        var rows: [(text: String, fontSize: CGFloat, role: Role)] = [(item.text, 60, .current)]
        if let source = item.source { rows.insert((source, 42, .source), at: 0) }
        let strings = rows.map { row -> NSAttributedString in
            let text = CaptionText.tail(row.text) {
                self.string($0, size: row.fontSize, role: row.role).size().width <= width
            }
            return string(text, size: row.fontSize, role: row.role)
        }
        let total = strings.reduce(0) { $0 + ceil($1.size().height) }
        var y = (size.height - total) / 2
        for line in strings {
            let h = ceil(line.size().height)
            line.draw(with: CGRect(x: 64, y: y, width: width, height: h),
                      options: .usesLineFragmentOrigin, context: nil)
            y += h
        }
    }

    /// Bottom anchored: the active caption first, then older ones while they fit.
    private func drawRows(_ size: CGSize) {
        let width = size.width - 112
        let available = size.height - 48
        let isLog = scene.style == .log
        var blocks: [(string: NSAttributedString, height: CGFloat)] = []

        if let item = scene.items.last {
            var scale: CGFloat = isLog ? 0.65 : 1
            repeat {
                blocks = []
                if let source = item.source {
                    let line = string(CaptionText.latest(source, maxCharacters: 60, maxWords: 36),
                                      size: 44 * scale, role: .source)
                    blocks.append((line, height(line, width)))
                }
                let line = string(CaptionText.latest(item.text, maxCharacters: 60, maxWords: 36),
                                  size: 60 * scale, role: .current,
                                  fresh: scene.style == .karaoke ? freshFrom : 0)
                blocks.append((line, height(line, width)))
                scale -= 0.06
            } while blocks.reduce(0, { $0 + $1.height }) > available && scale > 0.35
        } else {
            let waiting = string("Waiting for speech…", size: 48, role: .source)
            blocks = [(waiting, height(waiting, width))]
        }
        var used = blocks.reduce(0) { $0 + $1.height }
        let limit = isLog ? 8 : 3

        for item in scene.items.dropLast().reversed().prefix(limit) {
            var group: [(string: NSAttributedString, height: CGFloat)] = []
            let texts = isLog ? [item.source, item.text].compactMap { $0 } : [item.text]
            for text in texts {
                let line = string(CaptionText.latest(text, maxCharacters: 60, maxWords: 36),
                                  size: isLog ? 32 : 36, role: .past)
                group.append((line, height(line, width)))
            }
            let groupHeight = group.reduce(0) { $0 + $1.height } + 12
            if used + groupHeight > available { break }
            used += groupHeight
            blocks.insert(contentsOf: group, at: 0)
        }

        var y = size.height - 24 - used + slide
        for block in blocks {
            block.string.draw(with: CGRect(x: 56, y: y, width: width, height: block.height),
                              options: .usesLineFragmentOrigin, context: nil)
            y += block.height + (block.string.length > 0 ? 3 : 0)
        }
    }

    // MARK: - Output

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
