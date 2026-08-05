import QuickLook
import SwiftUI
import UndefinedsModels

struct FilesResourceDetail: View {
    @ObservedObject var viewModel: FilesExperienceModel
    let source: URL

    var body: some View {
        Group {
            if let entry = viewModel.entry(for: source),
               entry.openMode == .structuredDataTable || entry.openMode == .lockedVocabTable {
                FilesStructuredResourceView(viewModel: viewModel, entry: entry)
            } else {
                FilesOrdinaryResourceDetail(viewModel: viewModel, source: source)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    viewModel.presentedSheet = .sidecars(source: source)
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .accessibilityLabel("Inspect metadata and access")
            }
        }
    }
}

private struct FilesOrdinaryResourceDetail: View {
    @ObservedObject var viewModel: FilesExperienceModel
    let source: URL

    private var entry: PodFileEntry? {
        viewModel.entry(for: source)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                actionCard
                metadataCard
                if let warning = entry?.metadataWarning {
                    Label(warning.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding()
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(entry?.name ?? PodFileURL.displayName(for: source))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        viewModel.presentedSheet = .rename(
                            source: source,
                            currentName: entry?.name ?? PodFileURL.displayName(for: source)
                        )
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button {
                        viewModel.presentedSheet = .copy(sources: [source])
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    Button {
                        viewModel.presentedSheet = .move(sources: [source])
                    } label: {
                        Label("Move", systemImage: "folder")
                    }
                    Button(role: .destructive) {
                        viewModel.presentDelete([source])
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 13) {
            Image(systemName: contentKind.symbolName)
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(contentKind.tint)
                .frame(width: 96, height: 96)
                .background(contentKind.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 22))

            Text(entry?.name ?? PodFileURL.displayName(for: source))
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(contentKind.displayName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
    }

    private var actionCard: some View {
        VStack(spacing: 10) {
            if shouldShowSource {
                Button {
                    viewModel.presentedSheet = .editor(source: source)
                } label: {
                    Label(contentKind == .rdf ? "View Source" : "Edit Source", systemImage: contentKind == .rdf ? "eye" : "pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    viewModel.presentedSheet = .preview(source: source)
                } label: {
                    Label("Preview, Download or Share", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    viewModel.presentedSheet = .preview(source: source)
                } label: {
                    Label("Preview, Download or Share", systemImage: "eye")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            Button {
                UIPasteboard.general.url = source
                viewModel.statusMessage = "URI copied."
            } label: {
                Label("Copy URI", systemImage: "link")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var metadataCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Details")
                .font(.headline)
            FilesMetadataRow(label: "Type", value: entry?.metadata?.mimeType ?? contentKind.displayName)
            if let byteCount = entry?.metadata?.byteCount {
                FilesMetadataRow(label: "Size", value: ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))
            }
            if let modifiedAt = entry?.metadata?.modifiedAt {
                FilesMetadataRow(label: "Modified", value: modifiedAt.formatted(date: .abbreviated, time: .shortened))
            }
            if let etag = entry?.metadata?.etag {
                FilesMetadataRow(label: "ETag", value: etag)
            }
            FilesMetadataRow(label: "URI", value: source.absoluteString)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var contentKind: PodFileContentKind {
        entry?.contentKind ?? PodFileContentKind.classify(url: source, mimeType: nil, isContainer: false)
    }

    private var shouldShowSource: Bool {
        guard contentKind.canShowSource else { return false }
        let maximumTextBytes: Int64 = 5 * 1_024 * 1_024
        return (entry?.metadata?.byteCount ?? 0) <= maximumTextBytes
    }
}

private struct FilesMetadataRow: View {
    let label: String
    let value: String

    var body: some View {
        LabeledContent(label) {
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .lineLimit(3)
        }
        .font(.subheadline)
    }
}

struct FilesPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: FilesExperienceModel
    let source: URL

    @State private var localURL: URL?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if let localURL {
                    QuickLookPreview(fileURL: localURL)
                        .ignoresSafeArea(edges: .bottom)
                } else if isLoading {
                    ProgressView("Preparing preview…")
                } else {
                    ContentUnavailableView {
                        Label("Preview Unavailable", systemImage: "exclamationmark.icloud")
                    } description: {
                        Text(errorMessage ?? "The file could not be downloaded.")
                    } actions: {
                        Button("Try Again") {
                            Task { await load() }
                        }
                    }
                }
            }
            .navigationTitle(PodFileURL.displayName(for: source))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if let localURL {
                        ShareLink(item: localURL) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .task(id: source) {
                await load()
            }
            .onDisappear {
                removeLocalFile()
            }
        }
    }

    private func load() async {
        removeLocalFile()
        isLoading = true
        errorMessage = nil
        do {
            let downloadedURL = try await viewModel.download(source)
            guard Task.isCancelled == false else {
                Self.removeDownloadedFile(downloadedURL)
                return
            }
            localURL = downloadedURL
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func removeLocalFile() {
        guard let localURL else { return }
        Self.removeDownloadedFile(localURL)
        self.localURL = nil
    }

    private static func removeDownloadedFile(_ fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL)
        let parent = fileURL.deletingLastPathComponent()
        if parent.deletingLastPathComponent().lastPathComponent == "LinXFiles" {
            try? FileManager.default.removeItem(at: parent)
        }
    }
}

private struct QuickLookPreview: UIViewControllerRepresentable {
    let fileURL: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(fileURL: fileURL)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.fileURL != fileURL else { return }
        context.coordinator.fileURL = fileURL
        controller.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var fileURL: URL

        init(fileURL: URL) {
            self.fileURL = fileURL
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            fileURL as NSURL
        }
    }
}

struct FilesTextEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: FilesExperienceModel
    let source: URL

    @State private var document: PodTextDocument?
    @State private var text = ""
    @State private var originalText = ""
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var hasConflict = false
    @State private var isConfirmingDiscard = false

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading source…")
                } else if document != nil {
                    editor
                } else {
                    ContentUnavailableView {
                        Label("Unable to Open Source", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage ?? "The file could not be loaded.")
                    } actions: {
                        Button("Try Again") { Task { await load() } }
                    }
                }
            }
            .navigationTitle(PodFileURL.displayName(for: source))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        if isDirty { isConfirmingDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isReadOnly == false {
                        Button(isSaving ? "Saving…" : "Save") {
                            Task { await save() }
                        }
                        .disabled(isDirty == false || isSaving)
                    }
                }
            }
            .task(id: source) {
                await load()
            }
            .interactiveDismissDisabled(isDirty)
            .alert("Discard changes?", isPresented: $isConfirmingDiscard) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Your unsaved changes will be lost.")
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            if isReadOnly {
                Label("RDF source is read-only in this version.", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.thinMaterial)
            } else if hasConflict {
                HStack {
                    Label("The remote file changed.", systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote.weight(.medium))
                    Spacer()
                    Button("Reload") { Task { await load() } }
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.orange.opacity(0.12))
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.1))
            }

            Group {
                if isReadOnly {
                    ScrollView([.horizontal, .vertical]) {
                        Text(text)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(12)
                    }
                } else {
                    TextEditor(text: $text)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .disabled(isSaving)
                        .padding(.horizontal, 6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Text(statusText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(10)
            }
        }
    }

    private var isDirty: Bool { text != originalText }
    private var isReadOnly: Bool { document?.isReadOnlyRDF == true }

    private var statusText: String {
        if isSaving { return "Saving" }
        if hasConflict { return "Conflict" }
        if isDirty { return "Edited" }
        return isReadOnly ? "Read only" : "Saved"
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        hasConflict = false
        do {
            let loaded = try await viewModel.readText(source)
            document = loaded
            text = loaded.text
            originalText = loaded.text
        } catch is CancellationError {
            return
        } catch {
            document = nil
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func save() async {
        guard let document, isReadOnly == false else { return }
        errorMessage = nil
        hasConflict = false

        if document.mimeType.lowercased().contains("json") || source.pathExtension.lowercased() == "json" {
            guard let data = text.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) != nil
            else {
                errorMessage = PodFileError.invalidJSON.localizedDescription
                return
            }
        }

        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await viewModel.saveText(document, content: text)
            self.document = saved
            originalText = saved.text
        } catch let error as PodFileError where error == .conflict {
            hasConflict = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
