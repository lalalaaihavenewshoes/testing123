import Foundation

struct CaptionSegment: Codable, Sendable, Equatable {
    let id: Int
    let text: String
    let isFinal: Bool
    let start: Date
    let end: Date
}

/// What the broadcast extension publishes. Several recent segments are kept so that
/// coalesced notifications do not lose finished lines.
struct CaptionSnapshot: Codable, Sendable {
    var session: String
    var isRunning: Bool
    var error: String?
    var segments: [CaptionSegment]
    var updatedAt: Date
}

enum SharedStore {
    static let notificationName = "com.bilisubs.captions.updated"
    private static let snapshotKey = "captionSnapshot"
    private static let localeKey = "sourceLocale"

    /// Sideloading tools may rename the App Group, so find the real one at run time.
    static let groupID: String? = {
        let configured = Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String
            ?? "group.com.bilisubs.shared"
        let altStore = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        let candidates = altStore.filter { $0.hasPrefix(configured) }
            + provisionedGroups().sorted()
            + [configured]
        return candidates.first {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        }
    }()

    private static func provisionedGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              let body = String(text[start.lowerBound..<end.upperBound]).data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    private static var defaults: UserDefaults? {
        groupID.flatMap { UserDefaults(suiteName: $0) }
    }

    static var sourceLocale: String {
        get { defaults?.string(forKey: localeKey) ?? "zh-CN" }
        set { defaults?.set(newValue, forKey: localeKey) }
    }

    static func publish(_ snapshot: CaptionSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: snapshotKey)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(notificationName as CFString),
                                             nil, nil, true)
    }

    static func read() -> CaptionSnapshot? {
        guard let data = defaults?.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(CaptionSnapshot.self, from: data)
    }
}

/// Thread-safe writer used by the extension.
final class CaptionPublisher: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot = CaptionSnapshot(session: UUID().uuidString, isRunning: true,
                                           error: nil, segments: [], updatedAt: Date())

    var session: String {
        lock.withLock { snapshot.session }
    }

    func add(_ segment: CaptionSegment) {
        update {
            $0.segments.removeAll { $0.id == segment.id }
            $0.segments.append(segment)
            $0.segments = Array($0.segments.suffix(12))
            $0.error = nil
        }
    }

    func fail(_ message: String) { update { $0.error = message } }
    func setRunning(_ running: Bool) { update { $0.isRunning = running } }

    private func update(_ change: (inout CaptionSnapshot) -> Void) {
        lock.withLock {
            change(&snapshot)
            snapshot.updatedAt = Date()
            SharedStore.publish(snapshot)
        }
    }
}
