import AVFoundation
import SwiftUI
@preconcurrency import Translation

struct ContentView: View {
    @StateObject private var model = CaptionCoordinator()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var flipped = false
    @State private var showHistory = false
    @State private var downloadConfiguration: TranslationSession.Configuration?

    var body: some View {
        let coordinator = model
        VStack(spacing: 0) {
            topBar
            captions
                .rotationEffect(.degrees(flipped ? 180 : 0))
            // PiP needs its source layer on screen, so it doubles as a small preview.
            HStack {
                Spacer()
                VideoSurface(displayLayer: model.renderer.displayLayer)
                    .frame(width: 192, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal)
            bottomBar
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showHistory) {
            NavigationStack { HistoryView(model: model) }
        }
        .task { await model.activate() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.recover() }
        }
        .onChange(of: model.isListening) { _, listening in
            UIApplication.shared.isIdleTimerDisabled = listening
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange)
            .receive(on: DispatchQueue.main)) { _ in model.recover() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.ended.rawValue { model.recover() }
        }
        .translationTask(model.viewConfiguration) { session in
            nonisolated(unsafe) let active = session
            await CaptionCoordinator.serve(active, for: coordinator)
        }
        .background {
            // A second task so downloading does not disturb live translation.
            Color.clear.translationTask(downloadConfiguration) { session in
                nonisolated(unsafe) let active = session
                do {
                    try await active.prepareTranslation()
                    await coordinator.report("Translation languages are ready.")
                } catch {
                    await coordinator.report("Download failed: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Circle()
                    .fill(model.isListening ? Color.green : Color.gray)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading) {
                    Text("iPad Microphone").font(.headline)
                    Text(model.isListening ? "Listening" : "Paused")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: downloadLanguages) {
                    Image(systemName: "arrow.down.circle").font(.title2)
                }
                .accessibilityLabel("Download Languages")
                Button { showHistory = true } label: {
                    Image(systemName: "clock.arrow.circlepath").font(.title2)
                }
                .accessibilityLabel("History")
            }
            HStack {
                Picker("Spoken language", selection: $model.sourceID) {
                    ForEach(SpeechLanguage.all) { Text($0.name).tag($0.id) }
                }
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Picker("Translate to", selection: $model.targetID) {
                    ForEach(SpeechLanguage.all.filter { $0.id != "zh-TW" }) {
                        Text($0.name).tag($0.translationID)
                    }
                }
            }
            Picker("Display mode", selection: $model.mode) {
                ForEach(DisplayMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if let notice = model.notice {
                Text(notice).font(.footnote).foregroundStyle(.orange)
            }
        }
        .padding()
    }

    private func downloadLanguages() {
        if downloadConfiguration == nil {
            downloadConfiguration = model.pairConfiguration
        } else {
            downloadConfiguration?.source = model.pairConfiguration.source
            downloadConfiguration?.target = model.pairConfiguration.target
            downloadConfiguration?.invalidate()
        }
    }

    // MARK: - Captions

    private var captions: some View {
        let large: CGFloat = sizeClass == .regular ? 44 : 30
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if model.lines.isEmpty {
                        Text(model.isListening ? "Start speaking…" : "Paused")
                            .font(.system(size: large))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.lines) { line in
                        VStack(alignment: .leading, spacing: 6) {
                            if model.mode != .translated {
                                Text(line.original)
                                    .font(.system(size: model.mode == .original ? large : large * 0.65))
                                    .foregroundStyle(model.mode == .original ? Color.white : Color.gray)
                            }
                            if model.mode != .original {
                                Text(line.translation.isEmpty ? "…" : line.translation)
                                    .font(.system(size: large, weight: .medium))
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.lines) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    // MARK: - Bottom toolbar

    private var bottomBar: some View {
        HStack {
            ToolButton(title: "Clear", icon: "trash") { model.clearScreen() }
            ToolButton(title: model.isListening ? "Pause" : "Resume",
                       icon: model.isListening ? "pause.circle.fill" : "mic.circle.fill") {
                model.toggleListening()
            }
            ToolButton(title: "Flip", icon: "arrow.up.arrow.down") { flipped.toggle() }
            PiPButton(pip: model.pip)
        }
        .padding()
    }
}

private struct ToolButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
        }
    }
}

private struct PiPButton: View {
    @ObservedObject var pip: PiPController

    var body: some View {
        VStack {
            ToolButton(title: pip.isActive ? "Stop PiP" : "Start PiP",
                       icon: pip.isActive ? "pip.exit" : "pip.enter") { pip.toggle() }
                .disabled(!(pip.isPossible || pip.isActive))
            if let error = pip.errorMessage {
                Text(error).font(.caption2).foregroundStyle(.red)
            }
        }
    }
}

#Preview {
    ContentView()
}
