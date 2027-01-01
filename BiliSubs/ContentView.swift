import SwiftUI
@preconcurrency import Translation

struct ContentView: View {
    @StateObject private var model = CaptionCoordinator()
    @Environment(\.scenePhase) private var scenePhase
    @State private var downloadConfiguration: TranslationSession.Configuration?

    var body: some View {
        let coordinator = model
        NavigationStack {
            Form {
                Section {
                    VideoSurface(displayLayer: model.renderer.displayLayer)
                        .aspectRatio(3.2, contentMode: .fit)
                        .listRowInsets(EdgeInsets())
                    Text(model.status).font(.footnote).foregroundStyle(.secondary)
                    if let notice = model.notice {
                        Text(notice).font(.footnote).foregroundStyle(.orange)
                    }
                    if SharedStore.groupID == nil {
                        Text("App Group unavailable: captions from other apps cannot reach this app.")
                            .font(.footnote).foregroundStyle(.red)
                    }
                }

                Section("Languages") {
                    Picker("Spoken", selection: $model.sourceID) {
                        ForEach(SpeechLanguage.all) { Text($0.name).tag($0.id) }
                    }
                    Picker("Translate to", selection: $model.targetID) {
                        ForEach(SpeechLanguage.all.filter { $0.id != "zh-TW" }) {
                            Text($0.name).tag($0.translationID)
                        }
                    }
                    Picker("Show", selection: $model.mode) {
                        ForEach(DisplayMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Button("Download Languages") {
                        if downloadConfiguration == nil {
                            downloadConfiguration = model.pairConfiguration
                        } else {
                            downloadConfiguration?.source = model.pairConfiguration.source
                            downloadConfiguration?.target = model.pairConfiguration.target
                            downloadConfiguration?.invalidate()
                        }
                    }
                }

                Section {
                    PiPButton(pip: model.pip)
                    if !model.micOn {
                        BroadcastPicker().frame(width: 220, height: 48)
                    }
                    Toggle("Microphone mode (nearby speech)", isOn: Binding(
                        get: { model.micOn },
                        set: { on in Task { await model.setMicrophone(on) } }))
                } footer: {
                    Text("Start PiP, then Start Translating, then open the other app. "
                         + "Restart the broadcast after changing the spoken language.")
                }

                Section {
                    NavigationLink("Translation History") { HistoryView(model: model) }
                }
            }
            .navigationTitle("BiliSubs")
        }
        .task { await model.activate() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.resumeAudio() }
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
}

private struct PiPButton: View {
    @ObservedObject var pip: PiPController

    var body: some View {
        Button { pip.toggle() } label: {
            Label(pip.isActive ? "Stop Picture in Picture" : "Start Picture in Picture",
                  systemImage: pip.isActive ? "pip.exit" : "pip.enter")
        }
        .disabled(!(pip.isPossible || pip.isActive))
        if let error = pip.errorMessage {
            Text(error).font(.footnote).foregroundStyle(.red)
        }
    }
}

#Preview {
    ContentView()
}
