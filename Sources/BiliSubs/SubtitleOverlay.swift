import AVFoundation
import SwiftUI

/// Draggable, pinch-resizable subtitle box placed relative to the visible video area.
struct SubtitleOverlay: View {
    @ObservedObject var model: PlayerViewModel
    @ObservedObject var pip: PiPController

    @State private var dragStart: CGPoint?
    @State private var scaleStart: CGFloat?

    var body: some View {
        GeometryReader { geometry in
            let rect = videoRect(in: geometry.size)
            // While PiP is active the text is burned into the video instead.
            if !pip.isActive, !model.currentSubtitleText.isEmpty {
                Text(model.currentSubtitleText)
                    .font(.system(size: max(model.fontScale * rect.height, 12), weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(8)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: rect.width * 0.9)
                    .contentShape(Rectangle())
                    .gesture(drag(in: rect))
                    .simultaneousGesture(pinch)
                    .position(x: rect.minX + model.subtitlePosition.x * rect.width,
                              y: rect.minY + model.subtitlePosition.y * rect.height)
            }
        }
    }

    private func videoRect(in size: CGSize) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        guard model.videoSize.width > 0, model.videoSize.height > 0 else { return bounds }
        return AVMakeRect(aspectRatio: model.videoSize, insideRect: bounds)
    }

    private func drag(in rect: CGRect) -> some Gesture {
        // Global space: the box moves during the drag, so local translations would jitter.
        DragGesture(coordinateSpace: .global)
            .onChanged { value in
                let start = dragStart ?? model.subtitlePosition
                dragStart = start
                model.subtitlePosition = CGPoint(
                    x: clamp(start.x + value.translation.width / max(rect.width, 1), 0.05, 0.95),
                    y: clamp(start.y + value.translation.height / max(rect.height, 1), 0.05, 0.95))
            }
            .onEnded { _ in dragStart = nil }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = scaleStart ?? model.fontScale
                scaleStart = start
                model.fontScale = clamp(start * value.magnification, 0.03, 0.12)
            }
            .onEnded { _ in scaleStart = nil }
    }

    private func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(max(value, low), high)
    }
}
