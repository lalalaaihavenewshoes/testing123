import Foundation

enum BackgroundKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case dark = "Solid Dark"
    case light = "Solid Light"
    case aero = "Aero Glass"
    case image = "My Picture"
    var id: String { rawValue }
}

struct PiPAppearance: Codable, Equatable, Sendable {
    var background = BackgroundKind.aero
    var opacity = 1.0
    var cornerRadius = 40.0
    var borderGlow = true
    var textShadow = true
    var textStroke = false
    var imageVersion = 0
}

struct AppSettings: Codable, Equatable, Sendable {
    var engine = EngineKind.legacy
    var whisperModel = "base"
    var sourceID = "zh-CN"
    var targetID = "en-US"
    var mode = DisplayMode.bilingual
    var style = CaptionStyle.stacked
    var appearance = PiPAppearance()
    var reducedGloss = false
    var tuning = AudioTuning()
    var session = SessionOptions()
    var segmentation = SegmentationConfig()
    var throttleMS = 300.0
    var restartInterval = 45.0

    private static let key = "settings.v1"

    static func load() -> AppSettings {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode(AppSettings.self, from: data) {
            return saved
        }
        var settings = AppSettings()
        settings.sourceID = defaults.string(forKey: "source") ?? settings.sourceID
        settings.targetID = defaults.string(forKey: "target") ?? settings.targetID
        return settings
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
