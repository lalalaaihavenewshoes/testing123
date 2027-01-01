import SwiftUI
import UniformTypeIdentifiers

struct TextDocument: FileDocument {
    static var srtType: UTType { UTType(filenameExtension: "srt") ?? .plainText }
    static var readableContentTypes: [UTType] { [.plainText, srtType] }

    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct HistoryView: View {
    @ObservedObject var model: CaptionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var document = TextDocument(text: "")
    @State private var contentType = UTType.plainText
    @State private var exporting = false

    private var sessions: [(id: String, entries: [HistoryEntry])] {
        Dictionary(grouping: model.history, by: \.session)
            .map { (id: $0.key, entries: $0.value.sorted { $0.start < $1.start }) }
            .sorted { $0.entries[0].start > $1.entries[0].start }
    }

    var body: some View {
        List {
            if model.history.isEmpty {
                Text("No captions yet.").foregroundStyle(.secondary)
            }
            ForEach(sessions, id: \.id) { session in
                Section {
                    ForEach(session.entries) { entry in
                        VStack(alignment: .leading) {
                            Text(entry.original).foregroundStyle(.secondary)
                            if !entry.translation.isEmpty { Text(entry.translation) }
                        }
                        .textSelection(.enabled)
                    }
                } header: {
                    HStack {
                        Text(session.entries[0].start, format: .dateTime.month().day().hour().minute())
                        Spacer()
                        Menu("Export") {
                            Button("Plain text") {
                                export(HistoryStore.plainText(session.entries), as: .plainText)
                            }
                            Button("SRT") {
                                export(HistoryStore.srt(session.entries), as: TextDocument.srtType)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
            ToolbarItem(placement: .destructiveAction) {
                Button("Delete All", role: .destructive) { model.clearHistory() }
            }
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentType: contentType, defaultFilename: "BiliSubs") { result in
            if case .failure(let error) = result { model.report(error.localizedDescription) }
        }
    }

    private func export(_ text: String, as type: UTType) {
        document = TextDocument(text: text)
        contentType = type
        exporting = true
    }
}
