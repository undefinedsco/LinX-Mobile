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
    @State private var isShowingTree = false

    var body: some View {
        NavigationStack(path: $viewModel.navigationPath) {
            FilesBrowserView(
                viewModel: viewModel,
                presentation: .phone,
                onShowTree: { isShowingTree = true }
            )
                .navigationDestination(for: FilesRoute.self) { route in
                    switch route {
                    case .container:
                        FilesBrowserView(
                            viewModel: viewModel,
                            presentation: .phone,
                            onShowTree: { isShowingTree = true }
                        )
                    case .resource(let url):
                        FilesResourceDetail(viewModel: viewModel, source: url)
                    case .pendingChanges:
                        FilesPendingChangesView(viewModel: viewModel)
                    }
                }
        }
        .sheet(isPresented: $isShowingTree) {
            NavigationStack {
                FilesDirectorySidebar(
                    viewModel: viewModel,
                    pushesFavoriteResource: true,
                    onNavigate: { isShowingTree = false }
                )
                .navigationTitle("Explorer")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { isShowingTree = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

private struct FilesSplitScene: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        NavigationSplitView {
            FilesDirectorySidebar(viewModel: viewModel, pushesFavoriteResource: false)
                .navigationTitle("Files")
        } content: {
            FilesBrowserView(viewModel: viewModel, presentation: .split, onShowTree: nil)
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
    let pushesFavoriteResource: Bool
    var onNavigate: (() -> Void)?

    var body: some View {
        List {
            Section {
                Picker("Scope", selection: $viewModel.primaryScope) {
                    ForEach(FilesPrimaryScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .pickerStyle(.segmented)

                Button {
                    if pushesFavoriteResource {
                        viewModel.navigationPath.append(.pendingChanges)
                    } else {
                        viewModel.presentedSheet = .pendingChanges
                    }
                    onNavigate?()
                } label: {
                    HStack {
                        Label("Pending Changes", systemImage: "tray.full.fill")
                        Spacer()
                        if viewModel.pendingProposalCount > 0 {
                            Text("\(viewModel.pendingProposalCount)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(LinxChatPalette.accent.opacity(0.14), in: Capsule())
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            if viewModel.favorites.isEmpty == false {
                Section("Favorites") {
                    ForEach(viewModel.favorites, id: \.id) { favorite in
                        Button {
                            viewModel.openFavorite(favorite, pushesResource: pushesFavoriteResource)
                            onNavigate?()
                        } label: {
                            Label(favorite.title, systemImage: "star.fill")
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section("Pod Tree") {
                ForEach(filteredTreeRoots) { node in
                    FilesTreeBranch(node: node, viewModel: viewModel, onNavigate: onNavigate)
                }
            }

            if viewModel.breadcrumbContainers.count > 1 {
                Section("Breadcrumb") {
                    ForEach(viewModel.breadcrumbContainers, id: \.self) { container in
                        let index = viewModel.breadcrumbContainers.firstIndex(of: container) ?? 0
                        Button {
                            viewModel.selectContainer(at: index)
                            onNavigate?()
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
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $viewModel.treeSearchText, prompt: "Search loaded folders")
    }

    private var filteredTreeRoots: [FilesTreeNode] {
        let query = viewModel.treeSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty == false else { return viewModel.treeRootNodes }
        return viewModel.treeRootNodes.filter { node in
            node.title.localizedCaseInsensitiveContains(query)
                || viewModel.treeChildren[node.id]?.contains(where: {
                    $0.name.localizedCaseInsensitiveContains(query)
                }) == true
        }
    }
}

private struct FilesTreeBranch: View {
    let node: FilesTreeNode
    @ObservedObject var viewModel: FilesExperienceModel
    var onNavigate: (() -> Void)?

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if viewModel.treeLoading.contains(node.id) {
                ProgressView()
                    .controlSize(.small)
            } else if let error = viewModel.treeErrors[node.id] {
                Button("Retry: \(error.localizedDescription)") {
                    Task { await viewModel.loadTreeChildren(node.id, force: true) }
                }
                .font(.caption)
            } else if children.isEmpty {
                Text("No subfolders")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(children) { entry in
                    FilesTreeBranch(
                        node: FilesTreeNode(
                            url: entry.url,
                            title: entry.name,
                            systemImage: "folder.fill"
                        ),
                        viewModel: viewModel,
                        onNavigate: onNavigate
                    )
                }
            }
        } label: {
            Button {
                viewModel.selectTreeContainer(node.id)
                onNavigate?()
            } label: {
                Label(node.title, systemImage: node.systemImage)
                    .lineLimit(1)
                    .foregroundStyle(node.id == viewModel.currentContainerURL ? LinxChatPalette.accent : .primary)
            }
            .buttonStyle(.plain)
        }
        .onChange(of: isExpanded) { _, expanded in
            guard expanded else { return }
            Task { await viewModel.loadTreeChildren(node.id) }
        }
        .task(id: viewModel.treeSearchText) {
            guard viewModel.treeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                return
            }
            await viewModel.loadTreeChildren(node.id)
        }
    }

    private var children: [PodFileEntry] {
        let values = viewModel.treeChildren[node.id] ?? []
        let query = viewModel.treeSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty == false else { return values }
        return values.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
}

private enum FilesBrowserPresentation: Equatable {
    case phone
    case split
}

private struct FilesBrowserView: View {
    @ObservedObject var viewModel: FilesExperienceModel
    let presentation: FilesBrowserPresentation
    let onShowTree: (() -> Void)?
    @State private var isSelecting = false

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
                    fileCollection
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
                        if viewModel.searchText.isEmpty,
                           viewModel.primaryScope == .all,
                           let container = viewModel.currentContainerURL {
                            Button("Create Folder") {
                                viewModel.presentedSheet = .createFolder(container: container)
                            }
                        } else if viewModel.primaryScope != .all {
                            Button("Show All Files") { viewModel.primaryScope = .all }
                        }
                    }
                } else {
                    fileCollection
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
            if let onShowTree {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onShowTree) {
                        Image(systemName: "sidebar.left")
                    }
                    .accessibilityLabel("Open folder tree")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(isSelecting ? "Done" : "Edit") {
                    isSelecting.toggle()
                    if isSelecting == false {
                        viewModel.selectedURLs.removeAll()
                    }
                }
                FilesAddMenu(viewModel: viewModel)
                Button {
                    if presentation == .phone {
                        viewModel.navigationPath.append(.pendingChanges)
                    } else {
                        viewModel.presentedSheet = .pendingChanges
                    }
                } label: {
                    Image(systemName: viewModel.pendingProposalCount > 0 ? "tray.full.fill" : "tray")
                }
                .accessibilityLabel("Pending changes: \(viewModel.pendingProposalCount)")
                FilesLayoutMenu(viewModel: viewModel)
                FilesSortMenu(viewModel: viewModel)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isEditing == false {
                FilesBrowserControls(viewModel: viewModel)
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

    @ViewBuilder
    private var fileCollection: some View {
        if viewModel.layoutMode == .grid {
            fileGrid
        } else {
            fileList
        }
    }

    private var fileList: some View {
        List {
            ForEach(viewModel.visibleEntries) { entry in
                Button { handleOpen(entry) } label: {
                    HStack(spacing: 10) {
                        if isEditing {
                            Image(systemName: viewModel.selectedURLs.contains(entry.url) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(viewModel.selectedURLs.contains(entry.url) ? LinxChatPalette.accent : .secondary)
                        }
                        PodFileRow(
                            entry: entry,
                            isFavorite: viewModel.favoriteTargetURIs.contains(entry.url.absoluteString)
                        )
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

    private var fileGrid: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 132, maximum: 190), spacing: 12)],
                spacing: 12
            ) {
                ForEach(viewModel.visibleEntries) { entry in
                    Button { handleOpen(entry) } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top) {
                                Image(systemName: entry.contentKind.symbolName)
                                    .font(.system(size: 34, weight: .light))
                                    .foregroundStyle(entry.isContainer ? LinxChatPalette.accent : entry.contentKind.tint)
                                Spacer()
                                if isEditing {
                                    Image(systemName: viewModel.selectedURLs.contains(entry.url) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(viewModel.selectedURLs.contains(entry.url) ? LinxChatPalette.accent : .secondary)
                                } else if viewModel.favoriteTargetURIs.contains(entry.url.absoluteString) {
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                }
                            }
                            Text(entry.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(entry.contentKind.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .frame(minHeight: 132, alignment: .topLeading)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .overlay {
                            if viewModel.selectedURLs.contains(entry.url) {
                                RoundedRectangle(cornerRadius: 14)
                                    .stroke(LinxChatPalette.accent, lineWidth: 2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        FilesEntryContextMenu(entry: entry, viewModel: viewModel)
                    }
                    .accessibilityIdentifier("files.grid.\(entry.url.absoluteString)")
                }
            }
            .padding(12)
        }
    }

    private var title: String {
        guard let current = viewModel.currentContainerURL,
              current != viewModel.rootURL
        else { return viewModel.primaryScope == .all ? "Files" : viewModel.primaryScope.title }
        return PodFileURL.displayName(for: current)
    }

    private var isEditing: Bool {
        isSelecting
    }

    private func handleOpen(_ entry: PodFileEntry) {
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
    }
}

private struct PodFileRow: View {
    let entry: PodFileEntry
    let isFavorite: Bool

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
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .accessibilityLabel("Favorite")
            }
            if entry.isContainer {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct FilesBrowserControls: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        VStack(spacing: 8) {
            Picker("Files scope", selection: $viewModel.primaryScope) {
                ForEach(FilesPrimaryScope.allCases) { scope in
                    Text(scope.title).tag(scope)
                }
            }
            .pickerStyle(.segmented)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Menu {
                        filterButton("All Types", value: "")
                        filterButton("Text", value: "text")
                        filterButton("Media & PDF", value: "media")
                        filterButton("Structured", value: "structured")
                    } label: {
                        Label(mimeLabel, systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .buttonStyle(.bordered)

                    Menu {
                        Button("All Tags") { viewModel.tagFilter = "" }
                        ForEach(viewModel.availableTags, id: \.self) { tag in
                            Button(tag) { viewModel.tagFilter = tag }
                        }
                    } label: {
                        Label(viewModel.tagFilter.isEmpty ? "Tags" : viewModel.tagFilter, systemImage: "tag")
                    }
                    .buttonStyle(.bordered)

                    if viewModel.mimeFilter.isEmpty == false || viewModel.tagFilter.isEmpty == false {
                        Button("Clear") {
                            viewModel.mimeFilter = ""
                            viewModel.tagFilter = ""
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var mimeLabel: String {
        switch viewModel.mimeFilter {
        case "text": "Text"
        case "media": "Media"
        case "structured": "Structured"
        case "": "Type"
        default: viewModel.mimeFilter
        }
    }

    private func filterButton(_ title: String, value: String) -> some View {
        Button(title) { viewModel.mimeFilter = value }
    }
}

private struct FilesLayoutMenu: View {
    @ObservedObject var viewModel: FilesExperienceModel

    var body: some View {
        Menu {
            Picker("View", selection: $viewModel.layoutMode) {
                Label("List", systemImage: "list.bullet").tag(FilesLayoutMode.list)
                Label("Grid", systemImage: "square.grid.2x2").tag(FilesLayoutMode.grid)
            }
        } label: {
            Image(systemName: viewModel.layoutMode == .list ? "list.bullet" : "square.grid.2x2")
        }
        .accessibilityLabel("File view layout")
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

            Button {
                present { .addWeb(container: $0) }
            } label: {
                Label("Add Web Source", systemImage: "link.badge.plus")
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
            Task { await viewModel.toggleFavorite(entry) }
        } label: {
            Label(
                viewModel.favoriteTargetURIs.contains(entry.url.absoluteString)
                    ? "Remove Favorite" : "Add Favorite",
                systemImage: viewModel.favoriteTargetURIs.contains(entry.url.absoluteString)
                    ? "star.slash" : "star"
            )
        }

        Button {
            viewModel.presentedSheet = .sidecars(source: entry.url)
        } label: {
            Label("Metadata & Access", systemImage: "sidebar.right")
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
