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
    @State private var query = ""
    @State private var document = TextDocument(text: "")
    @State private var contentType = UTType.plainText
    @State private var exporting = false
    @State private var confirmingDelete = false

    private var sessions: [(id: String, entries: [HistoryEntry])] {
        Dictionary(grouping: HistoryStore.search(model.history, query), by: \.session)
            .map { (id: $0.key, entries: $0.value.sorted { $0.timestamp < $1.timestamp }) }
            .sorted { $0.entries[0].timestamp > $1.entries[0].timestamp }
    }

    var body: some View {
        List {
            if sessions.isEmpty {
                Text(query.isEmpty ? "No captions yet." : "No matches.").foregroundStyle(.secondary)
            }
            ForEach(sessions, id: \.id) { session in
                Section {
                    ForEach(session.entries) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.timestamp, format: .dateTime.hour().minute().second())
                                .font(.caption).foregroundStyle(.secondary)
                            Text(entry.original).foregroundStyle(.secondary)
                            if !entry.translated.isEmpty { Text(entry.translated) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .contextMenu {
                            Button("Copy") { UIPasteboard.general.string = HistoryStore.plainText([entry]) }
                        }
                    }
                } header: {
                    HStack {
                        Text(session.entries[0].timestamp, format: .dateTime.month().day().hour().minute())
                        Spacer()
                        Menu("Export") { actions(session.entries) }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search original or translation")
        .navigationTitle("History")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu("All") { actions(HistoryStore.search(model.history, query)) }
            }
            ToolbarItem(placement: .destructiveAction) {
                Button("Delete All", role: .destructive) { confirmingDelete = true }
            }
        }
        .confirmationDialog("Delete all history?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { model.clearHistory() }
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentType: contentType, defaultFilename: "BiliSubs") { result in
            if case .failure(let error) = result { model.report(error.localizedDescription) }
        }
    }

    @ViewBuilder
    private func actions(_ entries: [HistoryEntry]) -> some View {
        Button("Copy") { UIPasteboard.general.string = HistoryStore.plainText(entries) }
        Button("Export TXT") { export(HistoryStore.plainText(entries), as: .plainText) }
        Button("Export SRT") { export(HistoryStore.srt(entries), as: TextDocument.srtType) }
    }

    private func export(_ text: String, as type: UTType) {
        document = TextDocument(text: text)
        contentType = type
        exporting = true
    }
}
