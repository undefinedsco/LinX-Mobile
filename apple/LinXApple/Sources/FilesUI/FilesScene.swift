import SwiftUI
import UIKit

struct FilesScene: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                FilesSplitScene(viewModel: viewModel)
            } else {
                FilesPhoneScene(viewModel: viewModel)
            }
        }
        .tint(LinxChatPalette.accent)
        .task {
            await viewModel.bootstrapIfNeeded()
        }
        .sheet(item: $viewModel.presentedSheet) { destination in
            FilesSheetHost(destination: destination, viewModel: viewModel)
        }
        .alert(
            "Delete permanently?",
            isPresented: Binding(
                get: { viewModel.pendingDelete != nil },
                set: { if $0 == false { viewModel.pendingDelete = nil } }
            ),
            presenting: viewModel.pendingDelete
        ) { request in
            Button("Delete", role: .destructive) {
                Task { await viewModel.deleteConfirmed(request) }
            }
            Button("Cancel", role: .cancel) {
                viewModel.pendingDelete = nil
            }
        } message: { request in
            Text(request.confirmationMessage)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            FilesStatusArea(viewModel: viewModel)
        }
    }
}

private struct FilesPhoneScene: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        NavigationStack(path: $viewModel.navigationPath) {
            FilesBrowserView(viewModel: viewModel, presentation: .phone)
                .navigationDestination(for: FilesRoute.self) { route in
                    switch route {
                    case .container:
                        FilesBrowserView(viewModel: viewModel, presentation: .phone)
                    case .resource(let url):
                        FilesResourceDetail(viewModel: viewModel, source: url)
                    }
                }
        }
    }
}

private struct FilesSplitScene: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        NavigationSplitView {
            FilesDirectorySidebar(viewModel: viewModel)
                .navigationTitle("Files")
        } content: {
            FilesBrowserView(viewModel: viewModel, presentation: .split)
                .navigationTitle(currentTitle)
        } detail: {
            if let selectedURL = viewModel.selectedEntryURL {
                FilesResourceDetail(viewModel: viewModel, source: selectedURL)
            } else {
                ContentUnavailableView(
                    "Select a File",
                    systemImage: "doc",
                    description: Text("Choose a file to preview its details.")
                )
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var currentTitle: String {
        guard let current = viewModel.currentContainerURL,
              current != viewModel.rootURL
        else { return "Pod" }
        return PodFileURL.displayName(for: current)
    }
}

private struct FilesDirectorySidebar: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        List {
            Section("Location") {
                ForEach(viewModel.breadcrumbContainers, id: \.self) { container in
                    let index = viewModel.breadcrumbContainers.firstIndex(of: container) ?? 0
                    Button {
                        viewModel.selectContainer(at: index)
                    } label: {
                        Label(
                            index == 0 ? "Pod" : PodFileURL.displayName(for: container),
                            systemImage: index == 0 ? "externaldrive.connected.to.line.below" : "folder"
                        )
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(container == viewModel.currentContainerURL ? LinxChatPalette.accent : .primary)
                }
            }

            let folders = viewModel.visibleEntries.filter(\.isContainer)
            if folders.isEmpty == false {
                Section("Folders") {
                    ForEach(folders) { entry in
                        Button {
                            viewModel.enterContainer(entry.url)
                        } label: {
                            Label(entry.name, systemImage: "folder.fill")
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

private enum FilesBrowserPresentation: Equatable {
    case phone
    case split
}

private struct FilesBrowserView: View {
    @Environment(\.editMode) private var editMode
    @ObservedObject var viewModel: FilesExperienceModel
    let presentation: FilesBrowserPresentation

    var body: some View {
        Group {
            switch viewModel.loadState {
            case .idle:
                ProgressView("Loading files…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loading:
                if viewModel.entries.isEmpty {
                    ProgressView("Loading files…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    fileList
                }
            case .failed(let error) where viewModel.entries.isEmpty:
                ContentUnavailableView {
                    Label("Unable to Load Files", systemImage: "exclamationmark.icloud")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    Button("Try Again") {
                        Task { await viewModel.retry() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            default:
                if viewModel.visibleEntries.isEmpty {
                    ContentUnavailableView {
                        Label(viewModel.searchText.isEmpty ? "No Files" : "No Results", systemImage: "folder")
                    } description: {
                        Text(viewModel.searchText.isEmpty
                            ? "Create a folder or upload a file to get started."
                            : "No item in this folder matches your search.")
                    } actions: {
                        if viewModel.searchText.isEmpty, let container = viewModel.currentContainerURL {
                            Button("Create Folder") {
                                viewModel.presentedSheet = .createFolder(container: container)
                            }
                        }
                    }
                } else {
                    fileList
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $viewModel.searchText, prompt: "Search this folder")
        .refreshable {
            await viewModel.refresh()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                FilesSortMenu(viewModel: viewModel)
                EditButton()
                FilesAddMenu(viewModel: viewModel)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isEditing, viewModel.selectedURLs.isEmpty == false {
                FilesSelectionBar(viewModel: viewModel)
            }
        }
        .overlay(alignment: .topTrailing) {
            if viewModel.isEnrichingMetadata {
                ProgressView()
                    .controlSize(.small)
                    .padding(10)
                    .accessibilityLabel("Loading file details")
            }
        }
    }

    private var fileList: some View {
        List {
            ForEach(viewModel.visibleEntries) { entry in
                Button {
                    if isEditing {
                        viewModel.toggleSelection(entry)
                    } else if presentation == .split {
                        if entry.isContainer {
                            viewModel.enterContainer(entry.url)
                        } else {
                            viewModel.selectedEntryURL = entry.url
                        }
                    } else {
                        viewModel.open(entry)
                    }
                } label: {
                    HStack(spacing: 10) {
                        if isEditing {
                            Image(systemName: viewModel.selectedURLs.contains(entry.url) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(viewModel.selectedURLs.contains(entry.url) ? LinxChatPalette.accent : .secondary)
                        }
                        PodFileRow(entry: entry)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    FilesEntryContextMenu(entry: entry, viewModel: viewModel)
                }
                .accessibilityIdentifier("files.row.\(entry.url.absoluteString)")
            }
        }
        .listStyle(.plain)
    }

    private var title: String {
        guard let current = viewModel.currentContainerURL,
              current != viewModel.rootURL
        else { return "Files" }
        return PodFileURL.displayName(for: current)
    }

    private var isEditing: Bool {
        editMode?.wrappedValue.isEditing == true
    }
}

private struct PodFileRow: View {
    let entry: PodFileEntry

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.contentKind.symbolName)
                .font(.title3)
                .foregroundStyle(entry.isContainer ? LinxChatPalette.accent : entry.contentKind.tint)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(entry.name)
                        .lineLimit(1)
                    if entry.metadataWarning != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Metadata unavailable")
                    }
                }

                HStack(spacing: 7) {
                    Text(entry.contentKind.displayName)
                    if let byteCount = entry.metadata?.byteCount, entry.isContainer == false {
                        Text(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))
                    }
                    if let modifiedAt = entry.metadata?.modifiedAt {
                        Text(modifiedAt, format: .relative(presentation: .named))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 8)
            if entry.isContainer {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct FilesSortMenu: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        Menu {
            Picker("Sort By", selection: Binding(
                get: { viewModel.sort.field },
                set: { viewModel.sort.field = $0 }
            )) {
                ForEach(PodFileSort.Field.allCases) { field in
                    Label(field.label, systemImage: field.symbolName).tag(field)
                }
            }

            Divider()
            Button {
                viewModel.sort.direction = viewModel.sort.direction == .ascending ? .descending : .ascending
            } label: {
                Label(
                    viewModel.sort.direction == .ascending ? "Ascending" : "Descending",
                    systemImage: viewModel.sort.direction == .ascending ? "arrow.up" : "arrow.down"
                )
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort files")
    }
}

private struct FilesAddMenu: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        Menu {
            Button {
                present { .createFolder(container: $0) }
            } label: {
                Label("New Folder", systemImage: "folder.badge.plus")
            }

            Button {
                present { .createFile(container: $0) }
            } label: {
                Label("New Text File", systemImage: "doc.badge.plus")
            }

            Button {
                present { .upload(container: $0) }
            } label: {
                Label("Upload", systemImage: "square.and.arrow.up")
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Add file or folder")
    }

    private func present(_ destination: (URL) -> FilesSheetDestination) {
        guard let container = viewModel.currentContainerURL else { return }
        viewModel.presentedSheet = destination(container)
    }
}

private struct FilesEntryContextMenu: View {
    let entry: PodFileEntry
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        if entry.isContainer {
            Button {
                viewModel.enterContainer(entry.url)
            } label: {
                Label("Open", systemImage: "folder")
            }
        } else {
            Button {
                viewModel.presentedSheet = entry.contentKind.canShowSource
                    ? .editor(source: entry.url)
                    : .preview(source: entry.url)
            } label: {
                Label(entry.contentKind.canShowSource ? "Open Source" : "Preview", systemImage: "eye")
            }
        }

        Button {
            viewModel.presentedSheet = .rename(source: entry.url, currentName: entry.name)
        } label: {
            Label("Rename", systemImage: "pencil")
        }

        Button {
            viewModel.presentedSheet = .copy(sources: [entry.url])
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
        }

        Button {
            viewModel.presentedSheet = .move(sources: [entry.url])
        } label: {
            Label("Move", systemImage: "folder")
        }

        Button {
            UIPasteboard.general.url = entry.url
            viewModel.statusMessage = "URI copied."
        } label: {
            Label("Copy URI", systemImage: "link")
        }

        Button(role: .destructive) {
            viewModel.presentDelete([entry.url])
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}

private struct FilesSelectionBar: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        HStack {
            Button {
                viewModel.presentedSheet = .copy(sources: selectedSources)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }

            Spacer()
            Button {
                viewModel.presentedSheet = .move(sources: selectedSources)
            } label: {
                Label("Move", systemImage: "folder")
            }

            Spacer()
            Button {
                UIPasteboard.general.string = selectedSources.map(\.absoluteString).joined(separator: "\n")
                viewModel.statusMessage = selectedSources.count == 1 ? "URI copied." : "URIs copied."
            } label: {
                Label("URI", systemImage: "link")
            }

            Spacer()
            Button(role: .destructive) {
                viewModel.presentDelete(selectedSources)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var selectedSources: [URL] {
        viewModel.selectedURLs.sorted { $0.absoluteString < $1.absoluteString }
    }
}

private struct FilesStatusArea: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        VStack(spacing: 0) {
            if let progress = viewModel.uploadProgress,
               progress.completedCount < progress.totalCount {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Uploading \(progress.completedCount) of \(progress.totalCount)")
                            .font(.footnote.weight(.medium))
                        Spacer()
                        Text(progress.fractionCompleted, format: .percent.precision(.fractionLength(0)))
                            .font(.caption.monospacedDigit())
                    }
                    ProgressView(value: progress.fractionCompleted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.thinMaterial)
            }

            if let message = viewModel.errorMessage ?? viewModel.statusMessage {
                HStack(spacing: 10) {
                    Image(systemName: viewModel.errorMessage == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(viewModel.errorMessage == nil ? LinxChatPalette.accent : .orange)
                    Text(message)
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if viewModel.errorMessage != nil {
                        Button("Retry") {
                            Task { await viewModel.retry() }
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    Button {
                        viewModel.dismissMessages()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.thinMaterial)
            }
        }
    }
}

extension PodFileContentKind {
    var symbolName: String {
        switch self {
        case .folder: "folder.fill"
        case .text: "doc.text"
        case .markdown: "text.document"
        case .json: "curlybraces.square"
        case .rdf: "point.3.connected.trianglepath.dotted"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .other: "doc"
        }
    }

    var displayName: String {
        switch self {
        case .folder: "Folder"
        case .text: "Text"
        case .markdown: "Markdown"
        case .json: "JSON"
        case .rdf: "RDF source"
        case .image: "Image"
        case .pdf: "PDF"
        case .other: "File"
        }
    }

    var tint: Color {
        switch self {
        case .image: .purple
        case .pdf: .red
        case .markdown: .blue
        case .json: .orange
        case .rdf: .indigo
        case .folder, .text, .other: .secondary
        }
    }

    var canShowSource: Bool {
        switch self {
        case .text, .markdown, .json, .rdf: true
        case .folder, .image, .pdf, .other: false
        }
    }
}

extension PodFileSort.Field {
    var label: String {
        switch self {
        case .name: "Name"
        case .type: "Type"
        case .size: "Size"
        case .modified: "Modified"
        }
    }

    var symbolName: String {
        switch self {
        case .name: "textformat"
        case .type: "doc"
        case .size: "arrow.left.and.right"
        case .modified: "clock"
        }
    }
}
