import PhotosUI
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: CaptionCoordinator
    @ObservedObject var models: ModelStore
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?

    var body: some View {
        Form {
            engineSection
            captionSection
            appearanceSection
            labSection
            chunkingSection
        }
        .scrollContentBackground(.hidden)
        .background(AeroBackground(reduced: model.settings.reducedGloss))
        .navigationTitle("Settings")
        .toolbar { Button("Done") { dismiss() } }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    model.setBackgroundImage(data)
                }
            }
        }
    }

    private var engineSection: some View {
        Section("Recognition Engine") {
            Picker("Engine", selection: $model.settings.engine) {
                ForEach(EngineKind.allCases) { Text($0.rawValue).tag($0) }
            }
            LabeledContent("Running now", value: model.isListening ? model.activeEngine : "Paused")
            if let notice = model.notice {
                Text(notice).font(.footnote).foregroundStyle(.orange)
            }
            if !WhisperSupport.isBuiltIn {
                Text("This build does not include whisper.cpp.").font(.footnote)
            }
            Picker("Whisper model", selection: $model.settings.whisperModel) {
                ForEach(WhisperModel.all) { Text($0.name).tag($0.id) }
            }
            ForEach(WhisperModel.all) { item in
                HStack {
                    Text("\(item.name) · \(item.size)").font(.footnote)
                    Spacer()
                    if let value = models.progress[item.id] {
                        ProgressView(value: value).frame(width: 90)
                    } else if models.installed.contains(item.id) {
                        Button("Delete", role: .destructive) { models.delete(item) }
                    } else {
                        Button("Download") { models.download(item) }
                    }
                }
                .buttonStyle(.borderless)
            }
            if let error = models.error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private var captionSection: some View {
        Section("Captions") {
            Picker("Style", selection: $model.settings.style) {
                ForEach(CaptionStyle.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Show", selection: $model.settings.mode) {
                ForEach(DisplayMode.allCases) { Text($0.rawValue).tag($0) }
            }
        }
    }

    private var appearanceSection: some View {
        Section("Appearance") {
            Toggle("Reduced Gloss / High Contrast", isOn: $model.settings.reducedGloss)
            Picker("PiP background", selection: $model.settings.appearance.background) {
                ForEach(BackgroundKind.allCases) { Text($0.rawValue).tag($0) }
            }
            PhotosPicker("Choose Picture", selection: $photo, matching: .images)
            slider("Opacity (over black)", $model.settings.appearance.opacity, 0.2...1, 0.05,
                   "\(Int(model.settings.appearance.opacity * 100))%")
            slider("Corner radius", $model.settings.appearance.cornerRadius, 0...100, 5,
                   "\(Int(model.settings.appearance.cornerRadius))")
            Toggle("Border glow", isOn: $model.settings.appearance.borderGlow)
            Toggle("Text shadow", isOn: $model.settings.appearance.textShadow)
            Toggle("Text outline", isOn: $model.settings.appearance.textStroke)
        }
    }

    private var labSection: some View {
        Section("Recognition Lab / Diagnostics") {
            MeterView(meter: model.meter)
            slider("Pre-amp gain", $model.settings.tuning.gainDB, 0...30, 1,
                   "+\(Int(model.settings.tuning.gainDB)) dB")
            Picker("Audio session mode", selection: $model.settings.session.mode) {
                ForEach(SessionMode.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Mix with other apps", isOn: $model.settings.session.mixWithOthers)
            Toggle("Bluetooth microphone", isOn: $model.settings.session.bluetoothMic)
            Toggle("High-pass filter (150 Hz)", isOn: $model.settings.tuning.highPass)
            Toggle("Low-pass filter (7 kHz)", isOn: $model.settings.tuning.lowPass)
            Toggle("Voice boost (2 kHz)", isOn: $model.settings.tuning.voiceBoost)
            Text("Turning mixing off can stop the other app's sound.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var chunkingSection: some View {
        Section("Chunking and Commit") {
            slider("Pause to commit", $model.settings.segmentation.pause, 0.6...5, 0.1,
                   String(format: "%.1f s", model.settings.segmentation.pause))
            slider("Max line length", $model.settings.segmentation.maxLength, 20...80, 5,
                   "\(Int(model.settings.segmentation.maxLength)) chars")
            Picker("Split on punctuation", selection: $model.settings.segmentation.splitOnClauses) {
                Text("Sentences only").tag(false)
                Text("Sentences and clauses").tag(true)
            }
            slider("Translation throttle", $model.settings.throttleMS, 100...1500, 50,
                   "\(Int(model.settings.throttleMS)) ms")
            slider("Restart interval (Apple Legacy)", $model.settings.restartInterval, 20...50, 5,
                   "\(Int(model.settings.restartInterval)) s")
            Button("Reset Lab to Defaults") {
                var defaults = model.settings
                defaults.tuning = AudioTuning()
                defaults.session = SessionOptions()
                defaults.segmentation = SegmentationConfig()
                defaults.throttleMS = AppSettings().throttleMS
                defaults.restartInterval = AppSettings().restartInterval
                model.settings = defaults
            }
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        _ step: Double, _ label: String) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: label)
            Slider(value: value, in: range, step: step)
        }
    }
}

private struct MeterView: View {
    @ObservedObject var meter: LevelMeter

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent("Mic level (RMS)", value: "\(Int(meter.level)) dB")
            ProgressView(value: Double(max(meter.level + 60, 0) / 60).clamped)
                .tint(meter.level > -6 ? .red : meter.level > -40 ? .green : .orange)
        }
    }
}

private extension Double {
    var clamped: Double { min(max(self, 0), 1) }
}
