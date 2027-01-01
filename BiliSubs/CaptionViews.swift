import SwiftUI

/// The on-screen version of the four caption styles.
struct CaptionsView: View {
    let lines: [CaptionLine]
    let style: CaptionStyle
    let mode: DisplayMode
    let isListening: Bool
    let large: CGFloat

    private var items: [DisplayItem] { lines.map { DisplayItem($0, mode: mode) } }

    var body: some View {
        if lines.isEmpty {
            Text(isListening ? "Start speaking…" : "Paused")
                .font(.system(size: large))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if style == .ticker {
            ticker
        } else {
            scrolling
        }
    }

    private var ticker: some View {
        VStack {
            Spacer()
            if let item = items.last {
                VStack(spacing: 4) {
                    if let source = item.source {
                        Text(source).font(.system(size: large * 0.6))
                            .lineLimit(1).truncationMode(.head)
                    }
                    Text(item.text).font(.system(size: large, weight: .bold))
                        .lineLimit(1).truncationMode(.head)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(.black.opacity(0.85))
            }
        }
    }

    private var scrolling: some View {
        let shown = items
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: style == .log ? 10 : 22) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        row(item, active: index == shown.count - 1, time: lines[index].start)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding()
                .animation(style == .karaoke ? .spring(duration: 0.45) : nil, value: shown.count)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: lines) { _, _ in
                withAnimation(style == .karaoke ? .easeOut(duration: 0.35) : nil) {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ item: DisplayItem, active: Bool, time: Date) -> some View {
        let size = style == .log ? large * 0.55 : (active ? large : large * 0.7)
        VStack(alignment: .leading, spacing: 4) {
            if style == .log {
                Text(time, format: .dateTime.hour().minute().second())
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let source = item.source {
                Text(source).font(.system(size: size * 0.7)).foregroundStyle(.white.opacity(0.75))
            }
            Text(item.text)
                .font(.system(size: size, weight: active ? .bold : .medium))
                .foregroundStyle(style == .karaoke && active ? Color.yellow : Color.white)
        }
        .opacity(active || style == .log ? 1 : 0.6)
        .scaleEffect(style == .karaoke && !active ? 0.94 : 1, anchor: .leading)
        .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
