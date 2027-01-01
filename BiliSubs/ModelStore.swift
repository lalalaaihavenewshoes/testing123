import Foundation

struct WhisperModel: Identifiable, Sendable {
    let id: String
    let name: String
    let size: String
    var file: String { "ggml-\(id).bin" }

    static let all = [
        WhisperModel(id: "tiny", name: "Tiny", size: "78 MB"),
        WhisperModel(id: "base", name: "Base", size: "148 MB"),
        WhisperModel(id: "small", name: "Small", size: "488 MB"),
        WhisperModel(id: "large-v3-turbo-q5_0", name: "Large v3 Turbo (very slow on CPU)", size: "574 MB")
    ]
}

/// Downloads GGML models into Application Support.
@MainActor
final class ModelStore: ObservableObject {
    @Published private(set) var installed: Set<String> = []
    @Published private(set) var progress: [String: Double] = [:]
    @Published var error: String? = nil

    init() { refresh() }

    nonisolated static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "Models")
    }

    nonisolated static func url(for id: String) -> URL? {
        guard let model = WhisperModel.all.first(where: { $0.id == id }) else { return nil }
        let url = folder.appending(path: model.file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func refresh() {
        installed = Set(WhisperModel.all.filter { Self.url(for: $0.id) != nil }.map(\.id))
    }

    func delete(_ model: WhisperModel) {
        try? FileManager.default.removeItem(at: Self.folder.appending(path: model.file))
        refresh()
    }

    func download(_ model: WhisperModel) {
        guard progress[model.id] == nil,
              let remote = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(model.file)")
        else { return }
        progress[model.id] = 0
        error = nil
        let task = Self.makeTask(remote, saveAs: Self.folder.appending(path: model.file))
        task.resume()
        Task {
            while task.state == .running {
                progress[model.id] = task.progress.fractionCompleted
                try? await Task.sleep(for: .milliseconds(500))
            }
            try? await Task.sleep(for: .milliseconds(500))
            progress[model.id] = nil
            refresh()
            if !installed.contains(model.id) { error = "Download of \(model.name) failed." }
        }
    }

    nonisolated private static func makeTask(_ remote: URL, saveAs destination: URL) -> URLSessionDownloadTask {
        URLSession.shared.downloadTask(with: remote) { temporary, response, _ in
            guard let temporary, (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.moveItem(at: temporary, to: destination)
        }
    }
}
