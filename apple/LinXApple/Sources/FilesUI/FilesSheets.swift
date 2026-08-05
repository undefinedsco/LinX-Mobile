import SwiftUI
import UniformTypeIdentifiers
import UndefinedsModels

struct FilesSheetHost: View {
    let destination: FilesSheetDestination
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        switch destination {
        case .createFile(let container):
            FilesCreateFileSheet(viewModel: viewModel, container: container)
        case .createFolder(let container):
            FilesNameSheet(
                title: "New Folder",
                actionTitle: "Create",
                initialName: "",
                placeholder: "Folder name"
            ) { name in
                _ = try await viewModel.createFolder(name: name, in: container)
            }
        case let .rename(source, currentName):
            FilesNameSheet(
                title: "Rename",
                actionTitle: "Rename",
                initialName: currentName,
                placeholder: "Name"
            ) { name in
                _ = try await viewModel.rename(source, to: name)
            }
        case .copy(let sources):
            FilesFolderPickerSheet(
                title: sources.count == 1 ? "Copy Item" : "Copy \(sources.count) Items",
                actionTitle: "Copy Here",
                sources: sources,
                viewModel: viewModel
            ) { destination in
                try await viewModel.copy(sources, to: destination)
            }
        case .move(let sources):
            FilesFolderPickerSheet(
                title: sources.count == 1 ? "Move Item" : "Move \(sources.count) Items",
                actionTitle: "Move Here",
                sources: sources,
                viewModel: viewModel
            ) { destination in
                try await viewModel.move(sources, to: destination)
            }
        case .editor(let source):
            FilesTextEditorSheet(viewModel: viewModel, source: source)
        case .preview(let source):
            FilesPreviewSheet(viewModel: viewModel, source: source)
        case .upload(let container):
            FilesUploadSheet(viewModel: viewModel, container: container)
        case .addWeb(let container):
            FilesAddWebSourceSheet(viewModel: viewModel, container: container)
        case .pendingChanges:
            NavigationStack {
                FilesPendingChangesView(viewModel: viewModel)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { dismissPendingChanges() }
                        }
                    }
            }
        case .sidecars(let source):
            FilesSidecarInspectorSheet(viewModel: viewModel, source: source)
        }
    }

    @Environment(\.dismiss) private var dismiss

    private func dismissPendingChanges() {
        dismiss()
    }
}

private struct FilesAddWebSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: FilesExperienceModel
    let container: URL

    @State private var sourceURI = ""
    @State private var title = ""
    @State private var sourceKind = FilesSourceIngestKind.url
    @State private var isImporting = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    private enum Field { case source, title }

    var body: some View {
        NavigationStack {
            Form {
                Section("Source") {
                    TextField("https://example.com/article", text: $sourceURI)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .source)
                    TextField("Card title", text: $title)
                        .focused($focusedField, equals: .title)
                    Picker("Kind", selection: $sourceKind) {
                        Text("Web page").tag(FilesSourceIngestKind.url)
                        Text("PDF").tag(FilesSourceIngestKind.pdf)
                        Text("Word").tag(FilesSourceIngestKind.doc)
                        Text("PowerPoint").tag(FilesSourceIngestKind.ppt)
                    }
                }

                Section {
                    Text(sourceKind == .url
                        ? "The page is fetched without Pod credentials and converted to Markdown with a 12,000-character limit."
                        : sourceKind == .pdf
                            ? "Text is extracted from the PDF when available. Image-only pages are not OCRed and remain queued as Ingest ranges."
                            : "Office extraction uses an adapter when available; otherwise a progressive Ingest placeholder is created.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let message = validationMessage ?? errorMessage {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Add Web Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isImporting ? "Importing…" : "Add") { submit() }
                        .disabled(validationMessage != nil || isImporting)
                }
            }
            .task { focusedField = .source }
        }
        .interactiveDismissDisabled(isImporting)
    }

    private var validationMessage: String? {
        let trimmedURI = sourceURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let components = URLComponents(string: trimmedURI),
            let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            components.host?.isEmpty == false,
            components.user == nil,
            components.password == nil
        else { return "Enter a valid HTTP or HTTPS URL without credentials." }
        guard title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return "Enter a card title."
        }
        return nil
    }

    private func submit() {
        guard validationMessage == nil, isImporting == false else { return }
        isImporting = true
        errorMessage = nil
        Task {
            do {
                _ = try await viewModel.importSource(
                    sourceURI: sourceURI.trimmingCharacters(in: .whitespacesAndNewlines),
                    title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                    sourceKind: sourceKind,
                    into: container
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isImporting = false
            }
        }
    }
}

private struct FilesNameSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let actionTitle: String
    let placeholder: String
    let action: (String) async throws -> Void

    @State private var name: String
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var isNameFocused: Bool

    init(
        title: String,
        actionTitle: String,
        initialName: String,
        placeholder: String,
        action: @escaping (String) async throws -> Void
    ) {
        self.title = title
        self.actionTitle = actionTitle
        self.placeholder = placeholder
        self.action = action
        _name = State(initialValue: initialName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(placeholder, text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isNameFocused)
                        .submitLabel(.done)
                        .onSubmit { submit() }
                } footer: {
                    if let validationMessage {
                        Text(validationMessage)
                            .foregroundStyle(.red)
                    } else if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : actionTitle) { submit() }
                        .disabled(validationMessage != nil || isSaving)
                }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(200))
                isNameFocused = true
            }
        }
        .presentationDetents([.medium])
    }

    private var validationMessage: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return "Enter a name." }
        return PodFileNameValidator.isValid(trimmed) ? nil : PodFileError.invalidName.localizedDescription
    }

    private func submit() {
        guard validationMessage == nil, isSaving == false else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                try await action(name.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}

private struct FilesCreateFileSheet: View {
    enum Format: String, CaseIterable, Identifiable {
        case text
        case markdown
        case json

        var id: Self { self }
        var label: String {
            switch self {
            case .text: "Text"
            case .markdown: "Markdown"
            case .json: "JSON"
            }
        }
        var mimeType: String {
            switch self {
            case .text: "text/plain; charset=utf-8"
            case .markdown: "text/markdown; charset=utf-8"
            case .json: "application/json"
            }
        }
        var pathExtension: String {
            switch self {
            case .text: "txt"
            case .markdown: "md"
            case .json: "json"
            }
        }
        var initialContent: String { self == .json ? "{}\n" : "" }
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: FilesExperienceModel
    let container: URL

    @State private var name = "untitled.txt"
    @State private var contents = ""
    @State private var format = Format.text
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    private enum Field { case name, contents }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    Section("File") {
                        TextField("File name", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .name)
                        Picker("Format", selection: $format) {
                            ForEach(Format.allCases) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        .onChange(of: format) { oldValue, newValue in
                            updateExtension(from: oldValue, to: newValue)
                        }
                    }

                    if let error = validationMessage ?? errorMessage {
                        Section {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .frame(maxHeight: 220)

                TextEditor(text: $contents)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focusedField, equals: .contents)
                    .padding(8)
                    .overlay(alignment: .topLeading) {
                        if contents.isEmpty {
                            Text("File contents")
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 17)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .navigationTitle("New Text File")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Creating…" : "Create") {
                        create()
                    }
                    .disabled(validationMessage != nil || isSaving)
                }
            }
            .task { focusedField = .name }
        }
    }

    private var validationMessage: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PodFileNameValidator.isValid(trimmed) else { return PodFileError.invalidName.localizedDescription }
        if format == .json,
           let data = contents.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) == nil {
            return PodFileError.invalidJSON.localizedDescription
        }
        return nil
    }

    private func updateExtension(from oldValue: Format, to newValue: Format) {
        if name.lowercased().hasSuffix(".\(oldValue.pathExtension)") {
            name = String(name.dropLast(oldValue.pathExtension.count)) + newValue.pathExtension
        }
        if contents.isEmpty || contents == oldValue.initialContent {
            contents = newValue.initialContent
        }
    }

    private func create() {
        guard validationMessage == nil else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                _ = try await viewModel.createFile(
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    contents: contents,
                    mimeType: format.mimeType,
                    in: container
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}

private struct FilesFolderPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let actionTitle: String
    let sources: [URL]
    @ObservedObject var viewModel: FilesExperienceModel
    let action: (URL) async throws -> Void

    @State private var path: [URL] = []
    @State private var folders: [PodFileEntry] = []
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if path.isEmpty == false {
                    Button {
                        path.removeLast()
                    } label: {
                        Label("Parent Folder", systemImage: "arrow.up.left")
                    }
                }

                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                } else if folders.isEmpty {
                    ContentUnavailableView("No Subfolders", systemImage: "folder")
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(folders) { folder in
                        Button {
                            path.append(folder.url)
                        } label: {
                            Label(folder.name, systemImage: "folder.fill")
                        }
                        .disabled(isDestinationInvalid(folder.url))
                    }
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Working…" : actionTitle) { submit() }
                        .disabled(isSaving || isDestinationInvalid(currentContainer))
                }
            }
            .task(id: currentContainer) {
                await loadFolders()
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var currentContainer: URL {
        path.last ?? viewModel.rootURL ?? URL(fileURLWithPath: "/")
    }

    private func isDestinationInvalid(_ destination: URL) -> Bool {
        let destinationString = destination.absoluteString
        return sources.contains { source in
            destination == source || destinationString.hasPrefix(Self.containerPrefix(for: source))
        }
    }

    private static func containerPrefix(for source: URL) -> String {
        source.absoluteString.hasSuffix("/") ? source.absoluteString : source.absoluteString + "/"
    }

    private func loadFolders() async {
        guard currentContainer.scheme != "file" else {
            isLoading = false
            errorMessage = PodFileError.unauthorized.localizedDescription
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            folders = try await viewModel.listFolders(in: currentContainer)
        } catch is CancellationError {
            return
        } catch {
            folders = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func submit() {
        guard isSaving == false, isDestinationInvalid(currentContainer) == false else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                try await action(currentContainer)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}

private struct FilesUploadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: FilesExperienceModel
    let container: URL

    @State private var importer: Importer?

    private enum Importer: Hashable, Identifiable {
        case files
        case folder
        var id: Self { self }
    }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    importer = .files
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Choose Files")
                            Text("Upload one or more documents.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "doc.badge.plus")
                    }
                }

                Button {
                    importer = .folder
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Choose Folder")
                            Text("The folder hierarchy is preserved. Symbolic links are rejected.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "folder.badge.plus")
                    }
                }
            }
            .navigationTitle("Upload")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: Binding(
                    get: { importer == .files },
                    set: { if $0 == false, importer == .files { importer = nil } }
                ),
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                handle(result)
            }
            .fileImporter(
                isPresented: Binding(
                    get: { importer == .folder },
                    set: { if $0 == false, importer == .folder { importer = nil } }
                ),
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                handle(result)
            }
        }
        .presentationDetents([.medium])
    }

    private func handle(_ result: Result<[URL], Error>) {
        importer = nil
        switch result {
        case .success(let urls):
            dismiss()
            Task { await viewModel.upload(urls, to: container) }
        case .failure(let error):
            guard (error as? CocoaError)?.code != .userCancelled else { return }
            viewModel.errorMessage = error.localizedDescription
        }
    }
}
