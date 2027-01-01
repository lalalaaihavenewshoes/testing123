import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var model = PlayerViewModel()
    @State private var input = ""
    @State private var showImporter = false

    private let subtitleTypes: [UTType] =
        [UTType(filenameExtension: "srt"), UTType(filenameExtension: "vtt"), .plainText].compactMap { $0 }

    var body: some View {
        VStack(spacing: 12) {
            inputBar

            ZStack {
                VideoSurface(displayLayer: model.renderer.displayLayer)
                if !model.hasVideo {
                    Text("No video loaded. Press play to preview subtitles.")
                        .foregroundStyle(.secondary)
                }
                SubtitleOverlay(model: model, pip: model.pip)
                if model.isLoading { ProgressView().controlSize(.large) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))

            if let error = model.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red)
            }

            transport
            subtitleControls
        }
        .padding()
        .preferredColorScheme(.dark)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: subtitleTypes) { result in
            switch result {
            case .success(let url): model.loadSubtitles(from: url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
    }

    private var inputBar: some View {
        HStack {
            TextField("BV link, .mp4 / .m3u8 URL, or .srt / .vtt URL", text: $input)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { model.open(input) }
            Button("Load") { model.open(input) }
                .buttonStyle(.borderedProminent)
            Button { showImporter = true } label: {
                Label("Subtitles", systemImage: "captions.bubble")
            }
            .buttonStyle(.bordered)
        }
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button { model.togglePlayback() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .keyboardShortcut(.space, modifiers: [])

            Text(format(model.currentTime)).monospacedDigit()
            Slider(
                value: Binding(get: { model.currentTime }, set: { model.scrub(to: $0) }),
                in: 0...max(model.duration, 1),
                onEditingChanged: { model.setScrubbing($0) }
            )
            .disabled(model.duration <= 0)
            Text(format(model.duration)).monospacedDigit()

            PiPButton(pip: model.pip, hasVideo: model.hasVideo)
        }
    }

    private var subtitleControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(model.title) · \(model.subtitleName)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack {
                Text("Offset \(model.subtitleOffset, specifier: "%+.1f") s")
                    .monospacedDigit()
                    .frame(width: 140, alignment: .leading)
                Slider(value: $model.subtitleOffset, in: -30...30, step: 0.1)
                Button("Reset") { model.subtitleOffset = 0 }
            }
            HStack {
                Text("Text size").frame(width: 140, alignment: .leading)
                Slider(value: $model.fontScale, in: 0.03...0.12)
                Button("Sample") { model.loadSample() }
            }
        }
    }

    private func format(_ seconds: TimeInterval) -> String {
        let total = Int(max(seconds, 0))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct PiPButton: View {
    @ObservedObject var pip: PiPController
    let hasVideo: Bool

    var body: some View {
        VStack {
            Button { pip.toggle() } label: {
                Image(systemName: pip.isActive ? "pip.exit" : "pip.enter")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .disabled(!hasVideo || !(pip.isPossible || pip.isActive))
            .accessibilityLabel("Picture in Picture")

            if let error = pip.errorMessage {
                Text(error).font(.caption2).foregroundStyle(.red)
            }
        }
    }
}

#Preview {
    ContentView()
}
