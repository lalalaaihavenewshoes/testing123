import AVFoundation
import SwiftUI
@preconcurrency import Translation

struct ContentView: View {
    @StateObject private var model = CaptionCoordinator()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var flipped = false
    @State private var showHistory = false
    @State private var showSettings = false
    @State private var downloadConfiguration: TranslationSession.Configuration?

    private var reduced: Bool { model.settings.reducedGloss }

    var body: some View {
        let coordinator = model
        VStack(spacing: 10) {
            topBar
            CaptionsView(lines: model.lines, style: model.settings.style, mode: model.settings.mode,
                         isListening: model.isListening, large: sizeClass == .regular ? 42 : 28)
                .glass(reduced: reduced)
                .rotationEffect(.degrees(flipped ? 180 : 0))
            // PiP needs its source layer on screen, so it doubles as a small preview.
            HStack {
                Spacer()
                VideoSurface(displayLayer: model.renderer.displayLayer)
                    .frame(width: 192, height: model.settings.style == .ticker ? 33 : 96)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
            }
            bottomBar
        }
        .padding(12)
        .background(AeroBackground(reduced: reduced))
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showHistory) {
            NavigationStack { HistoryView(model: model) }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsView(model: model, models: model.models) }
                .preferredColorScheme(.dark)
        }
        .task { await model.activate() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.recover() } else { model.flushHistory() }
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

    private var topBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                Circle()
                    .fill(model.isListening ? Color.green : Color.gray)
                    .frame(width: 12, height: 12)
                    .shadow(color: model.isListening ? .green : .clear, radius: 6)
                VStack(alignment: .leading) {
                    Text("iPad Microphone").font(.headline)
                    Text(model.isListening ? "Listening · \(model.activeEngine)" : "Paused")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                iconButton("arrow.down.circle", "Download Languages", action: downloadLanguages)
                iconButton("clock.arrow.circlepath", "History") { showHistory = true }
                iconButton("gearshape.fill", "Settings") { showSettings = true }
            }
            HStack {
                Picker("Spoken language", selection: $model.settings.sourceID) {
                    ForEach(SpeechLanguage.all) { Text($0.name).tag($0.id) }
                }
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Picker("Translate to", selection: $model.settings.targetID) {
                    ForEach(SpeechLanguage.all.filter { $0.id != "zh-TW" }) {
                        Text($0.name).tag($0.translationID)
                    }
                }
            }
            HStack {
                Picker("Display mode", selection: $model.settings.mode) {
                    ForEach(DisplayMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Style", selection: $model.settings.style) {
                    ForEach(CaptionStyle.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            if let notice = model.notice {
                Text(notice).font(.footnote).foregroundStyle(.yellow)
            }
        }
        .padding(12)
        .glass(reduced: reduced)
    }

    private func iconButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.title2).foregroundStyle(.white) }
            .accessibilityLabel(label)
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

    private var bottomBar: some View {
        HStack(alignment: .top) {
            OrbButton(title: "Clear", icon: "trash", tint: .blue, reduced: reduced) { model.clearScreen() }
            OrbButton(title: model.isListening ? "Pause" : "Resume",
                      icon: model.isListening ? "pause.fill" : "mic.fill",
                      tint: .green, reduced: reduced) { model.toggleListening() }
            OrbButton(title: "Flip", icon: "arrow.up.arrow.down", tint: .teal, reduced: reduced) {
                flipped.toggle()
            }
            PiPButton(pip: model.pip, reduced: reduced)
        }
        .padding(10)
        .glass(reduced: reduced, radius: 32)
    }
}

private struct PiPButton: View {
    @ObservedObject var pip: PiPController
    let reduced: Bool

    var body: some View {
        VStack {
            OrbButton(title: pip.isActive ? "Stop PiP" : "Start PiP",
                      icon: pip.isActive ? "pip.exit" : "pip.enter",
                      tint: .cyan, reduced: reduced) { pip.toggle() }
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
