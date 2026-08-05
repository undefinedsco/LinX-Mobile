import SwiftUI
import UndefinedsModels

struct FilesStructuredResourceView: View {
    @ObservedObject var viewModel: FilesExperienceModel
    let entry: PodFileEntry

    @State private var snapshot: FilesStructuredSnapshot?
    @State private var viewState: StructuredViewStateV1
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var editorTarget: StructuredCellEditorTarget?
    @State private var selectedSubjects = Set<String>()

    init(viewModel: FilesExperienceModel, entry: PodFileEntry) {
        self.viewModel = viewModel
        self.entry = entry
        _viewState = State(initialValue: .defaultValue(documentURI: entry.url.absoluteString))
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading structured data…")
            } else if let snapshot {
                VStack(spacing: 0) {
                    controls(snapshot)
                    Divider()
                    projectionContent(snapshot)
                }
            } else {
                ContentUnavailableView {
                    Label("Unable to Open Structured Data", systemImage: "tablecells")
                } description: {
                    Text(errorMessage ?? "The Resource could not be projected.")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            }
        }
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: entry.url) { await load() }
        .onChange(of: viewState) { _, state in persist(state) }
        .sheet(item: $editorTarget) { target in
            StructuredCellEditorSheet(target: target) { values, reason in
                await stage(target: target, nextValues: values, reason: reason)
            }
        }
    }

    private func controls(_ snapshot: FilesStructuredSnapshot) -> some View {
        VStack(spacing: 10) {
            Picker("View", selection: $viewState.viewMode) {
                Label("Table", systemImage: "tablecells").tag(StructuredViewStateV1.ViewMode.table)
                Label("Kanban", systemImage: "rectangle.3.group").tag(StructuredViewStateV1.ViewMode.kanban)
                Label("Board", systemImage: "rectangle.on.rectangle.angled").tag(StructuredViewStateV1.ViewMode.whiteboard)
                Label("Raw", systemImage: "chevron.left.forwardslash.chevron.right").tag(StructuredViewStateV1.ViewMode.raw)
            }
            .pickerStyle(.segmented)

            HStack(spacing: 12) {
                TextField("Search subjects and values", text: $viewState.searchText)
                    .textFieldStyle(.roundedBorder)

                Menu {
                    Button("All classes") { changeClassScope(nil) }
                    ForEach(classOptions(snapshot), id: \.self) { value in
                        Button(shortName(value)) { changeClassScope(value) }
                    }
                } label: {
                    Label(viewState.classScope.map(shortName) ?? "Class", systemImage: "scope")
                }

                Menu {
                    ForEach(snapshot.projection.predicates, id: \.self) { predicate in
                        Button {
                            toggleHidden(predicate)
                        } label: {
                            Label(
                                shortName(predicate),
                                systemImage: viewState.hiddenPredicates.contains(predicate) ? "eye.slash" : "eye"
                            )
                        }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("Visible columns")
            }
        }
        .padding(12)
        .background(.bar)
    }

    @ViewBuilder
    private func projectionContent(_ snapshot: FilesStructuredSnapshot) -> some View {
        switch viewState.viewMode {
        case .table:
            StructuredTableView(
                projection: filteredProjection(snapshot.projection),
                hiddenPredicates: Set(viewState.hiddenPredicates),
                sortKey: $viewState.sortKey,
                sortDirection: $viewState.sortDirection,
                onEdit: { editorTarget = $0 }
            )
            .accessibilityIdentifier("files.structured.table")
        case .kanban:
            StructuredKanbanView(
                projection: filteredProjection(snapshot.projection),
                state: $viewState,
                selectedSubjects: $selectedSubjects,
                onMove: { rows, predicate, next in
                    await stageMany(rows.map { row in
                        let previous = row.cells.first(where: { $0.predicate == predicate })?.values ?? []
                        return FilesStructuredCellDraft(
                            subject: row.subject,
                            predicate: predicate,
                            previousValues: previous,
                            nextValues: [next],
                            reason: "Move Kanban card"
                        )
                    })
                },
                onQuickCreate: { title, lane, predicate in
                    let subject = newSubject(named: title)
                    let label = snapshot.projection.predicates.first(where: {
                        $0 != predicate && $0.range(of: #"(name|label|title)$"#, options: [.regularExpression, .caseInsensitive]) != nil
                    }) ?? "http://www.w3.org/2000/01/rdf-schema#label"
                    return await stageMany([
                        FilesStructuredCellDraft(
                            subject: subject,
                            predicate: label,
                            previousValues: [],
                            nextValues: [title],
                            reason: "Quick create Kanban subject"
                        ),
                        FilesStructuredCellDraft(
                            subject: subject,
                            predicate: predicate,
                            previousValues: [],
                            nextValues: [lane],
                            reason: "Place new subject in Kanban lane"
                        ),
                    ])
                }
            )
        case .whiteboard:
            StructuredWhiteboardView(
                projection: filteredProjection(snapshot.projection),
                state: $viewState,
                selectedSubjects: $selectedSubjects,
                onQuickCreate: { title in
                    let subject = newSubject(named: title)
                    let label = snapshot.projection.predicates.first(where: {
                        $0.range(of: #"(name|label|title)$"#, options: [.regularExpression, .caseInsensitive]) != nil
                    }) ?? "http://www.w3.org/2000/01/rdf-schema#label"
                    return await stageMany([FilesStructuredCellDraft(
                        subject: subject,
                        predicate: label,
                        previousValues: [],
                        nextValues: [title],
                        reason: "Quick create Whiteboard subject"
                    )])
                },
                onConnect: { from, to, predicate in
                    guard let row = snapshot.projection.rows.first(where: { $0.subject.lexicalValue == from }) else {
                        return false
                    }
                    let previous = row.cells.first(where: { $0.predicate == predicate })?.values ?? []
                    let next = Array(Set(previous.map(\.lexicalValue) + [to])).sorted()
                    return await stageMany([FilesStructuredCellDraft(
                        subject: row.subject,
                        predicate: predicate,
                        previousValues: previous,
                        nextValues: next,
                        reason: "Connect Whiteboard subjects"
                    )])
                }
            )
        case .raw:
            ScrollView([.horizontal, .vertical]) {
                Text(snapshot.document.text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding()
                    .accessibilityIdentifier("files.structured.raw")
            }
        }
    }

    private func load() async {
        guard let service = viewModel.structuredService else {
            isLoading = false
            errorMessage = "Structured Files services are unavailable."
            return
        }
        isLoading = true
        errorMessage = nil
        if let webID = viewModel.currentWebID {
            viewState = viewModel.structuredViewStateStore.load(
                webID: webID,
                documentURI: entry.url.absoluteString
            )
        }
        do {
            snapshot = try await service.load(entry, classScope: viewState.classScope)
        } catch is CancellationError {
            return
        } catch {
            snapshot = nil
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func changeClassScope(_ value: String?) {
        viewState.classScope = value
        Task { await load() }
    }

    private func stage(
        target: StructuredCellEditorTarget,
        nextValues: [String],
        reason: String
    ) async {
        _ = await stageMany([FilesStructuredCellDraft(
            subject: target.subject,
            predicate: target.predicate,
            previousValues: target.previousValues,
            nextValues: nextValues,
            reason: reason
        )])
    }

    @discardableResult
    private func stageMany(_ drafts: [FilesStructuredCellDraft]) async -> Bool {
        guard drafts.isEmpty == false, let snapshot, let service = viewModel.structuredService else { return false }
        do {
            _ = try await service.stageCellChanges(snapshot: snapshot, drafts: drafts)
            await load()
            await viewModel.refreshPendingProposalCount()
            viewModel.statusMessage = drafts.count == 1
                ? "Pending change created."
                : "\(drafts.count) ordered pending changes created."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func newSubject(named title: String) -> FilesRdfTerm {
        let value = title.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let slug = value.isEmpty ? "subject" : String(value.prefix(48))
        return .namedNode("\(entry.url.absoluteString.split(separator: "#").first.map(String.init) ?? entry.url.absoluteString)#\(slug)-\(UUID().uuidString.lowercased())")
    }

    private func toggleHidden(_ predicate: String) {
        if let index = viewState.hiddenPredicates.firstIndex(of: predicate) {
            viewState.hiddenPredicates.remove(at: index)
        } else {
            viewState.hiddenPredicates.append(predicate)
        }
    }

    private func persist(_ state: StructuredViewStateV1) {
        guard let webID = viewModel.currentWebID else { return }
        viewModel.structuredViewStateStore.save(state, webID: webID)
    }

    private func filteredProjection(_ projection: FilesStructuredProjection) -> FilesStructuredProjection {
        let query = viewState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty == false else { return projection }
        let rows = projection.rows.filter { row in
            row.subject.lexicalValue.localizedCaseInsensitiveContains(query)
                || row.cells.contains { cell in
                    cell.predicate.localizedCaseInsensitiveContains(query)
                        || cell.values.contains { $0.lexicalValue.localizedCaseInsensitiveContains(query) }
                }
        }
        return FilesStructuredProjection(
            documentUri: projection.documentUri,
            sourceFormat: projection.sourceFormat,
            classScope: projection.classScope,
            namespaces: projection.namespaces,
            predicates: projection.predicates,
            rows: rows,
            warnings: projection.warnings
        )
    }

    private func classOptions(_ snapshot: FilesStructuredSnapshot) -> [String] {
        let type = "http://www.w3.org/1999/02/22-rdf-syntax-ns#type"
        return Array(Set(snapshot.canonicalProjection.rows.flatMap { row in
            row.cells.first(where: { $0.predicate == type })?.values.map(\.lexicalValue) ?? []
        })).sorted()
    }
}

private struct StructuredTableView: View {
    let projection: FilesStructuredProjection
    let hiddenPredicates: Set<String>
    @Binding var sortKey: String?
    @Binding var sortDirection: StructuredViewStateV1.SortDirection
    let onEdit: (StructuredCellEditorTarget) -> Void

    private let subjectWidth: CGFloat = 210
    private let cellWidth: CGFloat = 190

    var body: some View {
        if projection.rows.isEmpty {
            ContentUnavailableView("No Structured Rows", systemImage: "tablecells")
        } else {
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(sortedRows, id: \.subject.lexicalValue) { row in
                            HStack(spacing: 0) {
                                Text(shortName(row.subject.lexicalValue))
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                                    .frame(width: subjectWidth, alignment: .leading)
                                    .padding(10)
                                    .background(.background)
                                ForEach(predicates, id: \.self) { predicate in
                                    let cell = row.cells.first(where: { $0.predicate == predicate })
                                    Button {
                                        onEdit(StructuredCellEditorTarget(
                                            subject: row.subject,
                                            predicate: predicate,
                                            previousValues: cell?.values ?? [],
                                            valueKind: cell?.valueKind ?? .scalar
                                        ))
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text(cell?.values.map { shortName($0.lexicalValue) }.joined(separator: ", ") ?? "—")
                                                .lineLimit(2)
                                            if cell?.pending == true {
                                                Text("*").foregroundStyle(.orange).bold()
                                            }
                                        }
                                        .frame(width: cellWidth, alignment: .leading)
                                        .padding(10)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            Divider()
                        }
                    } header: {
                        HStack(spacing: 0) {
                            Text("Subject")
                                .frame(width: subjectWidth, alignment: .leading)
                                .padding(10)
                            ForEach(predicates, id: \.self) { predicate in
                                Button {
                                    if sortKey == predicate {
                                        sortDirection = sortDirection == .asc ? .desc : .asc
                                    } else {
                                        sortKey = predicate
                                        sortDirection = .asc
                                    }
                                } label: {
                                    HStack {
                                        Text(shortName(predicate)).lineLimit(1)
                                        if sortKey == predicate {
                                            Image(systemName: sortDirection == .asc ? "chevron.up" : "chevron.down")
                                        }
                                    }
                                    .frame(width: cellWidth, alignment: .leading)
                                    .padding(10)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .background(.bar)
                    }
                }
            }
        }
    }

    private var predicates: [String] {
        projection.predicates.filter { hiddenPredicates.contains($0) == false }
    }

    private var sortedRows: [FilesStructuredRow] {
        guard let sortKey else { return projection.rows }
        return projection.rows.sorted { lhs, rhs in
            let left = lhs.cells.first(where: { $0.predicate == sortKey })?.values.first?.lexicalValue ?? ""
            let right = rhs.cells.first(where: { $0.predicate == sortKey })?.values.first?.lexicalValue ?? ""
            return sortDirection == .asc
                ? left.localizedStandardCompare(right) == .orderedAscending
                : left.localizedStandardCompare(right) == .orderedDescending
        }
    }
}

private struct StructuredKanbanView: View {
    let projection: FilesStructuredProjection
    @Binding var state: StructuredViewStateV1
    @Binding var selectedSubjects: Set<String>
    let onMove: ([FilesStructuredRow], String, String) async -> Bool
    let onQuickCreate: (String, String, String) async -> Bool

    @State private var createLane: String?
    @State private var createTitle = ""
    @State private var isCreating = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Menu {
                    ForEach(projection.predicates, id: \.self) { predicate in
                        Button(shortName(predicate)) { state.kanban.groupingPredicate = predicate }
                    }
                } label: {
                    Label(state.kanban.groupingPredicate.map(shortName) ?? "Group predicate", systemImage: "square.3.layers.3d")
                }
                Spacer()
                Text("\(selectedSubjects.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let predicate = state.kanban.groupingPredicate {
                    Button {
                        moveSelected(direction: -1, predicate: predicate)
                    } label: {
                        Label("Move selected left", systemImage: "arrow.left")
                    }
                    .labelStyle(.iconOnly)
                    .disabled(canMoveSelected(direction: -1, predicate: predicate) == false)
                    Button {
                        moveSelected(direction: 1, predicate: predicate)
                    } label: {
                        Label("Move selected right", systemImage: "arrow.right")
                    }
                    .labelStyle(.iconOnly)
                    .disabled(canMoveSelected(direction: 1, predicate: predicate) == false)
                }
            }
            .padding(12)

            if let predicate = state.kanban.groupingPredicate {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(lanes(predicate), id: \.self) { lane in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Button {
                                        toggleCollapsed(lane)
                                    } label: {
                                        Label(
                                            shortName(lane),
                                            systemImage: state.kanban.collapsedLaneIds.contains(lane)
                                                ? "chevron.right"
                                                : "chevron.down"
                                        )
                                        .font(.headline)
                                    }
                                    .buttonStyle(.plain)
                                    Spacer()
                                    Text("\(rows(in: lane, predicate: predicate).count)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Button {
                                        createLane = lane
                                    } label: {
                                        Image(systemName: "plus")
                                    }
                                    .accessibilityLabel("Quick create in \(shortName(lane))")
                                }
                                if state.kanban.collapsedLaneIds.contains(lane) == false {
                                    LazyVStack(spacing: 10) {
                                        ForEach(rows(in: lane, predicate: predicate), id: \.subject.lexicalValue) { row in
                                            kanbanCard(row, lane: lane, predicate: predicate)
                                        }
                                    }
                                }
                            }
                            .padding(12)
                            .frame(width: 280, alignment: .topLeading)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
                            .dropDestination(for: String.self) { subjects, _ in
                                handleDrop(subjects, in: lane, before: nil, predicate: predicate)
                            }
                        }
                    }
                    .padding()
                }
            } else {
                ContentUnavailableView(
                    "Choose a Grouping Predicate",
                    systemImage: "rectangle.3.group",
                    description: Text("Moving a card between lanes creates an ordered proposal.")
                )
            }
        }
        .sheet(isPresented: Binding(
            get: { createLane != nil },
            set: { if $0 == false { createLane = nil } }
        )) {
            NavigationStack {
                Form {
                    TextField("Title", text: $createTitle)
                }
                .navigationTitle("Quick Create")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { createLane = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isCreating ? "Staging…" : "Stage") {
                            guard let lane = createLane,
                                  let predicate = state.kanban.groupingPredicate
                            else { return }
                            isCreating = true
                            Task {
                                if await onQuickCreate(createTitle, lane, predicate) {
                                    createLane = nil
                                    createTitle = ""
                                }
                                isCreating = false
                            }
                        }
                        .disabled(createTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreating)
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private func kanbanCard(_ row: FilesStructuredRow, lane: String, predicate: String) -> some View {
        let subject = row.subject.lexicalValue
        let allLanes = lanes(predicate)
        let index = allLanes.firstIndex(of: lane) ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if selectedSubjects.contains(subject) { selectedSubjects.remove(subject) }
                else { selectedSubjects.insert(subject) }
            } label: {
                HStack {
                    Image(systemName: selectedSubjects.contains(subject) ? "checkmark.circle.fill" : "circle")
                    Text(shortName(subject)).font(.subheadline.weight(.semibold))
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            HStack {
                Button {
                    guard index > 0 else { return }
                    Task { _ = await onMove([row], predicate, allLanes[index - 1]) }
                } label: { Image(systemName: "chevron.left") }
                .disabled(index == 0)
                Spacer()
                Button {
                    guard index + 1 < allLanes.count else { return }
                    Task { _ = await onMove([row], predicate, allLanes[index + 1]) }
                } label: { Image(systemName: "chevron.right") }
                .disabled(index + 1 >= allLanes.count)
            }
            .buttonStyle(.borderless)
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .draggable(subject) {
            Text(shortName(subject))
                .font(.caption.weight(.semibold))
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        }
        .dropDestination(for: String.self) { subjects, _ in
            handleDrop(subjects, in: lane, before: subject, predicate: predicate)
        }
        .accessibilityAction(named: "Move to previous lane") {
            guard index > 0 else { return }
            Task { _ = await onMove([row], predicate, allLanes[index - 1]) }
        }
        .accessibilityAction(named: "Move to next lane") {
            guard index + 1 < allLanes.count else { return }
            Task { _ = await onMove([row], predicate, allLanes[index + 1]) }
        }
    }

    private func handleDrop(
        _ payloads: [String],
        in targetLane: String,
        before targetSubject: String?,
        predicate: String
    ) -> Bool {
        let dragged = Set(payloads)
        let subjects = dragged.contains(where: selectedSubjects.contains)
            ? selectedSubjects
            : dragged
        let sourceRows = projection.rows.filter { subjects.contains($0.subject.lexicalValue) }
        guard sourceRows.isEmpty == false else { return false }
        let sourceLanes = Set(sourceRows.map { lane(for: $0, predicate: predicate) })
        if sourceLanes == Set([targetLane]) {
            var order = rows(in: targetLane, predicate: predicate).map { $0.subject.lexicalValue }
            order.removeAll(where: subjects.contains)
            let insertion = targetSubject.flatMap { order.firstIndex(of: $0) } ?? order.endIndex
            order.insert(contentsOf: sourceRows.map { $0.subject.lexicalValue }, at: insertion)
            state.kanban.cardOrder[targetLane] = order
        } else {
            Task { _ = await onMove(sourceRows, predicate, targetLane) }
        }
        return true
    }

    private func lane(for row: FilesStructuredRow, predicate: String) -> String {
        row.cells.first(where: { $0.predicate == predicate })?.values.first?.lexicalValue ?? "Unassigned"
    }

    private func toggleCollapsed(_ lane: String) {
        if let index = state.kanban.collapsedLaneIds.firstIndex(of: lane) {
            state.kanban.collapsedLaneIds.remove(at: index)
        } else {
            state.kanban.collapsedLaneIds.append(lane)
        }
    }

    private func canMoveSelected(direction: Int, predicate: String) -> Bool {
        guard selectedSubjects.isEmpty == false else { return false }
        let allLanes = lanes(predicate)
        let indices = projection.rows
            .filter { selectedSubjects.contains($0.subject.lexicalValue) }
            .compactMap { allLanes.firstIndex(of: lane(for: $0, predicate: predicate)) }
        guard indices.isEmpty == false else { return false }
        let target = direction < 0 ? (indices.min() ?? 0) - 1 : (indices.max() ?? 0) + 1
        return allLanes.indices.contains(target)
    }

    private func moveSelected(direction: Int, predicate: String) {
        let allLanes = lanes(predicate)
        let rows = projection.rows.filter { selectedSubjects.contains($0.subject.lexicalValue) }
        let indices = rows.compactMap { allLanes.firstIndex(of: lane(for: $0, predicate: predicate)) }
        guard indices.isEmpty == false else { return }
        let target = direction < 0 ? (indices.min() ?? 0) - 1 : (indices.max() ?? 0) + 1
        guard allLanes.indices.contains(target) else { return }
        Task { _ = await onMove(rows, predicate, allLanes[target]) }
    }

    private func lanes(_ predicate: String) -> [String] {
        let values = Set(projection.rows.flatMap { row in
            row.cells.first(where: { $0.predicate == predicate })?.values.map(\.lexicalValue) ?? ["Unassigned"]
        })
        let ordered = state.kanban.laneOrder.filter(values.contains)
        return ordered + values.subtracting(ordered).sorted()
    }

    private func rows(in lane: String, predicate: String) -> [FilesStructuredRow] {
        let rows = projection.rows.filter { row in
            let values = row.cells.first(where: { $0.predicate == predicate })?.values.map(\.lexicalValue) ?? []
            return lane == "Unassigned" ? values.isEmpty : values.contains(lane)
        }
        let order = state.kanban.cardOrder[lane] ?? []
        return rows.sorted {
            let left = order.firstIndex(of: $0.subject.lexicalValue) ?? Int.max
            let right = order.firstIndex(of: $1.subject.lexicalValue) ?? Int.max
            return left == right
                ? $0.subject.lexicalValue < $1.subject.lexicalValue
                : left < right
        }
    }
}

private struct StructuredWhiteboardView: View {
    private enum ActiveSheet: String, Identifiable {
        case create
        case relation
        var id: String { rawValue }
    }

    @Environment(\.undoManager) private var undoManager
    let projection: FilesStructuredProjection
    @Binding var state: StructuredViewStateV1
    @Binding var selectedSubjects: Set<String>
    let onQuickCreate: (String) async -> Bool
    let onConnect: (String, String, String) async -> Bool

    @StateObject private var controller = WhiteboardLayoutController()
    @State private var dragOrigins: [String: StructuredViewStateV1.WhiteboardState] = [:]
    @State private var resizeOrigins: [String: StructuredViewStateV1.WhiteboardState] = [:]
    @State private var cameraOrigin: StructuredViewStateV1.WhiteboardState?
    @State private var isPanning = false
    @State private var multiSelect = false
    @State private var activeSheet: ActiveSheet?
    @State private var createTitle = ""
    @State private var relationPredicate = ""
    @State private var isStaging = false

    private let worldSize = CGSize(width: 2_400, height: 1_800)

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                world
                    .frame(width: worldSize.width, height: worldSize.height)
                    .scaleEffect(controller.layout.camera.zoom, anchor: .topLeading)
                    .offset(x: controller.layout.camera.x, y: controller.layout.camera.y)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .clipped()
            .background(Color(uiColor: .secondarySystemBackground))
            .simultaneousGesture(panGesture)
            .simultaneousGesture(magnifyGesture)
            .safeAreaInset(edge: .bottom, spacing: 0) { boardToolbar }
        }
        .onAppear { synchronizeLayout() }
        .onChange(of: projection.rows) { _, _ in synchronizeLayout() }
        .onChange(of: controller.layout) { _, layout in state.whiteboard = layout }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .create: createSheet
            case .relation: relationSheet
            }
        }
    }

    private var world: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for x in stride(from: 0.0, through: worldSize.width, by: 80) {
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: worldSize.height))
                    context.stroke(path, with: .color(.secondary.opacity(0.12)), lineWidth: 1)
                }
                for y in stride(from: 0.0, through: worldSize.height, by: 80) {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: worldSize.width, y: y))
                    context.stroke(path, with: .color(.secondary.opacity(0.12)), lineWidth: 1)
                }
                for group in controller.layout.groups {
                    guard let bounds = groupBounds(group.id) else { continue }
                    context.fill(
                        Path(roundedRect: bounds, cornerRadius: 18),
                        with: .color(.blue.opacity(0.09))
                    )
                    context.stroke(
                        Path(roundedRect: bounds, cornerRadius: 18),
                        with: .color(.blue.opacity(0.35)),
                        lineWidth: 2
                    )
                }
                for relation in controller.layout.relations {
                    guard
                        let from = controller.nodes.first(where: { $0.subjectUri == relation.fromSubjectUri }),
                        let to = controller.nodes.first(where: { $0.subjectUri == relation.toSubjectUri })
                    else { continue }
                    var path = Path()
                    path.move(to: CGPoint(x: from.x + from.width / 2, y: from.y + from.height / 2))
                    path.addLine(to: CGPoint(x: to.x + to.width / 2, y: to.y + to.height / 2))
                    context.stroke(
                        path,
                        with: .color(relation.predicate == nil ? .secondary.opacity(0.55) : .accentColor),
                        lineWidth: relation.predicate == nil ? 2 : 3
                    )
                }
            }
            .frame(width: worldSize.width, height: worldSize.height)

            ForEach(controller.nodes.sorted(by: { $0.zIndex < $1.zIndex }), id: \.subjectUri) { node in
                whiteboardCard(node)
                    .zIndex(Double(node.zIndex))
            }
        }
    }

    private var boardToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Toggle("Pan", isOn: $isPanning).toggleStyle(.button)
                Toggle("Multi", isOn: $multiSelect).toggleStyle(.button)
                Button { zoom(by: -0.2) } label: { Image(systemName: "minus.magnifyingglass") }
                Text("\(Int(controller.layout.camera.zoom * 100))%")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 42)
                Button { zoom(by: 0.2) } label: { Image(systemName: "plus.magnifyingglass") }
                Divider().frame(height: 24)
                Button { activeSheet = .create } label: { Label("New", systemImage: "plus") }
                Button { duplicateSelection() } label: { Label("Copy", systemImage: "plus.square.on.square") }
                    .disabled(selectedSubjects.count != 1 || isStaging)
                Button { groupSelection() } label: { Label("Group", systemImage: "square.stack.3d.up") }
                    .disabled(selectedSubjects.count < 2)
                Button { ungroupSelection() } label: { Label("Ungroup", systemImage: "square.stack.3d.down.right") }
                    .disabled(selectedSubjects.isEmpty)
                Button { changeLayer(front: false) } label: { Label("Back", systemImage: "square.2.layers.3d.bottom.filled") }
                    .disabled(selectedSubjects.isEmpty)
                Button { changeLayer(front: true) } label: { Label("Front", systemImage: "square.2.layers.3d.top.filled") }
                    .disabled(selectedSubjects.isEmpty)
                Button { activeSheet = .relation } label: { Label("Link", systemImage: "link") }
                    .disabled(selectedSubjects.count != 2)
                Button(role: .destructive) { deleteSelection() } label: { Label("Delete", systemImage: "trash") }
                    .disabled(selectedSubjects.isEmpty)
                Divider().frame(height: 24)
                Button { controller.undo(using: undoManager) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(undoManager?.canUndo != true)
                Button { controller.redo(using: undoManager) } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                    .disabled(undoManager?.canRedo != true)
                Button("Arrange") { arrange() }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func whiteboardCard(_ node: StructuredViewStateV1.WhiteboardState.Node) -> some View {
        let selected = selectedSubjects.contains(node.subjectUri)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                Text(shortName(node.subjectUri)).font(.headline).lineLimit(1)
            }
            if let row = projection.rows.first(where: { $0.subject.lexicalValue == node.subjectUri }) {
                Text(row.cells.prefix(3).map { cell in
                    "\(shortName(cell.predicate)): \(cell.values.map { shortName($0.lexicalValue) }.joined(separator: ", "))\(cell.pending ? " *" : "")"
                }.joined(separator: "\n"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(4)
            }
        }
        .padding(12)
        .frame(width: node.width, height: node.height, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.accentColor : .clear, lineWidth: 3))
        .overlay(alignment: .bottomTrailing) {
            if selected {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption.weight(.bold))
                    .padding(9)
                    .background(.ultraThinMaterial, in: Circle())
                    .contentShape(Circle())
                    .gesture(resizeGesture(node))
                    .accessibilityLabel("Resize \(shortName(node.subjectUri))")
            }
        }
        .shadow(radius: 3, y: 1)
        .position(x: node.x + node.width / 2, y: node.y + node.height / 2)
        .onTapGesture { select(node.subjectUri) }
        .gesture(cardDragGesture(node))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { select(node.subjectUri) }
    }

    private func select(_ subject: String) {
        if multiSelect {
            if selectedSubjects.contains(subject) { selectedSubjects.remove(subject) }
            else { selectedSubjects.insert(subject) }
        } else {
            selectedSubjects = [subject]
        }
    }

    private func cardDragGesture(_ node: StructuredViewStateV1.WhiteboardState.Node) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard isPanning == false else { return }
                let origin = dragOrigins[node.subjectUri] ?? controller.layout
                dragOrigins[node.subjectUri] = origin
                let affected = affectedSubjects(for: node, in: origin)
                var next = origin
                let zoom = max(0.25, origin.camera.zoom)
                for index in next.nodes.indices where affected.contains(next.nodes[index].subjectUri) {
                    next.nodes[index].x += Double(value.translation.width) / zoom
                    next.nodes[index].y += Double(value.translation.height) / zoom
                }
                controller.preview(next)
            }
            .onEnded { _ in
                guard let origin = dragOrigins.removeValue(forKey: node.subjectUri) else { return }
                controller.commitPreview(undoFrom: origin, undoManager: undoManager, actionName: "Move card")
            }
    }

    private func resizeGesture(_ node: StructuredViewStateV1.WhiteboardState.Node) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let origin = resizeOrigins[node.subjectUri] ?? controller.layout
                resizeOrigins[node.subjectUri] = origin
                guard let original = origin.nodes.first(where: { $0.subjectUri == node.subjectUri }),
                      let index = origin.nodes.firstIndex(where: { $0.subjectUri == node.subjectUri })
                else { return }
                var next = origin
                let zoom = max(0.25, origin.camera.zoom)
                next.nodes[index].width = min(520, max(140, original.width + Double(value.translation.width) / zoom))
                next.nodes[index].height = min(360, max(88, original.height + Double(value.translation.height) / zoom))
                controller.preview(next)
            }
            .onEnded { _ in
                guard let origin = resizeOrigins.removeValue(forKey: node.subjectUri) else { return }
                controller.commitPreview(undoFrom: origin, undoManager: undoManager, actionName: "Resize card")
            }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 5)
            .onChanged { value in
                guard isPanning else { return }
                let origin = cameraOrigin ?? controller.layout
                cameraOrigin = origin
                var next = origin
                next.camera.x += Double(value.translation.width)
                next.camera.y += Double(value.translation.height)
                controller.preview(next)
            }
            .onEnded { _ in
                guard isPanning, let origin = cameraOrigin else { return }
                cameraOrigin = nil
                controller.commitPreview(undoFrom: origin, undoManager: undoManager, actionName: "Pan board")
            }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let origin = cameraOrigin ?? controller.layout
                cameraOrigin = origin
                var next = origin
                next.camera.zoom = min(3, max(0.25, origin.camera.zoom * Double(value.magnification)))
                controller.preview(next)
            }
            .onEnded { _ in
                guard let origin = cameraOrigin else { return }
                cameraOrigin = nil
                controller.commitPreview(undoFrom: origin, undoManager: undoManager, actionName: "Zoom board")
            }
    }

    private func affectedSubjects(
        for node: StructuredViewStateV1.WhiteboardState.Node,
        in layout: StructuredViewStateV1.WhiteboardState
    ) -> Set<String> {
        var subjects: Set<String> = selectedSubjects.contains(node.subjectUri) && selectedSubjects.count > 1
            ? selectedSubjects
            : [node.subjectUri]
        if let groupID = node.groupId {
            subjects.formUnion(layout.nodes.filter { $0.groupId == groupID }.map(\.subjectUri))
        }
        return subjects
    }

    private func synchronizeLayout() {
        let subjects = Set(projection.rows.map { $0.subject.lexicalValue })
        let hidden = Set(state.whiteboard.hiddenSubjectUris)
        var layout = state.whiteboard
        layout.nodes = layout.nodes.filter { subjects.contains($0.subjectUri) && hidden.contains($0.subjectUri) == false }
        var known = Set(layout.nodes.map(\.subjectUri))
        for (index, row) in projection.rows.enumerated()
        where known.contains(row.subject.lexicalValue) == false && hidden.contains(row.subject.lexicalValue) == false {
            layout.nodes.append(.init(
                subjectUri: row.subject.lexicalValue,
                x: Double(30 + (index % 4) * 240),
                y: Double(30 + (index / 4) * 150),
                width: 210,
                height: 120,
                zIndex: index,
                groupId: nil
            ))
            known.insert(row.subject.lexicalValue)
        }
        let groupIDs = Set(layout.nodes.compactMap(\.groupId))
        layout.groups.removeAll { groupIDs.contains($0.id) == false }
        layout.relations.removeAll {
            known.contains($0.fromSubjectUri) == false || known.contains($0.toSubjectUri) == false
        }
        controller.synchronize(layout)
    }

    private func arrange() {
        updateLayout(actionName: "Arrange board") { layout in
            for index in layout.nodes.indices {
                layout.nodes[index].x = Double(30 + (index % 4) * 240)
                layout.nodes[index].y = Double(30 + (index / 4) * 150)
                layout.nodes[index].zIndex = index
            }
        }
    }

    private func zoom(by delta: Double) {
        var next = controller.layout
        next.camera.zoom = min(3, max(0.25, next.camera.zoom + delta))
        controller.preview(next)
    }

    private func duplicateSelection() {
        guard let subject = selectedSubjects.first else { return }
        isStaging = true
        Task {
            _ = await onQuickCreate("Copy of \(shortName(subject))")
            isStaging = false
        }
    }

    private func groupSelection() {
        guard selectedSubjects.count > 1 else { return }
        updateLayout(actionName: "Group cards") { layout in
            let id = "group-\(UUID().uuidString.lowercased())"
            layout.groups.append(.init(id: id, title: "Group \(layout.groups.count + 1)", color: "#697A8F"))
            for index in layout.nodes.indices where selectedSubjects.contains(layout.nodes[index].subjectUri) {
                layout.nodes[index].groupId = id
            }
        }
    }

    private func ungroupSelection() {
        updateLayout(actionName: "Ungroup cards") { layout in
            let ids = Set(layout.nodes.filter { selectedSubjects.contains($0.subjectUri) }.compactMap(\.groupId))
            for index in layout.nodes.indices where ids.contains(layout.nodes[index].groupId ?? "") {
                layout.nodes[index].groupId = nil
            }
            layout.groups.removeAll { ids.contains($0.id) }
        }
    }

    private func changeLayer(front: Bool) {
        updateLayout(actionName: front ? "Bring cards forward" : "Send cards backward") { layout in
            let edge = front ? (layout.nodes.map(\.zIndex).max() ?? 0) : (layout.nodes.map(\.zIndex).min() ?? 0)
            var offset = 1
            for index in layout.nodes.indices where selectedSubjects.contains(layout.nodes[index].subjectUri) {
                layout.nodes[index].zIndex = edge + (front ? offset : -offset)
                offset += 1
            }
        }
    }

    private func deleteSelection() {
        guard selectedSubjects.isEmpty == false else { return }
        updateLayout(actionName: "Remove cards") { layout in
            layout.hiddenSubjectUris = Array(Set(layout.hiddenSubjectUris).union(selectedSubjects)).sorted()
            layout.nodes.removeAll { selectedSubjects.contains($0.subjectUri) }
            layout.relations.removeAll {
                selectedSubjects.contains($0.fromSubjectUri) || selectedSubjects.contains($0.toSubjectUri)
            }
            let groups = Set(layout.nodes.compactMap(\.groupId))
            layout.groups.removeAll { groups.contains($0.id) == false }
        }
        selectedSubjects.removeAll()
    }

    private func addRelation(predicate: String?) {
        let subjects = selectedSubjects.sorted()
        guard subjects.count == 2 else { return }
        updateLayout(actionName: "Connect cards") { layout in
            layout.relations.append(.init(
                id: "relation-\(UUID().uuidString.lowercased())",
                fromSubjectUri: subjects[0],
                toSubjectUri: subjects[1],
                label: predicate.map(shortName),
                predicate: predicate
            ))
        }
        activeSheet = nil
        relationPredicate = ""
    }

    private func updateLayout(
        actionName: String,
        _ update: (inout StructuredViewStateV1.WhiteboardState) -> Void
    ) {
        let before = controller.layout
        var next = before
        update(&next)
        controller.replace(next, undoFrom: before, undoManager: undoManager, actionName: actionName)
    }

    private func groupBounds(_ id: String) -> CGRect? {
        let nodes = controller.nodes.filter { $0.groupId == id }
        guard let first = nodes.first else { return nil }
        let left = nodes.reduce(first.x) { min($0, $1.x) } - 14
        let top = nodes.reduce(first.y) { min($0, $1.y) } - 14
        let right = nodes.reduce(first.x + first.width) { max($0, $1.x + $1.width) } + 14
        let bottom = nodes.reduce(first.y + first.height) { max($0, $1.y + $1.height) } + 14
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private var createSheet: some View {
        NavigationStack {
            Form { TextField("Title", text: $createTitle) }
                .navigationTitle("Quick Create")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { activeSheet = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isStaging ? "Staging…" : "Stage") {
                            let title = createTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            isStaging = true
                            Task {
                                if await onQuickCreate(title) {
                                    activeSheet = nil
                                    createTitle = ""
                                }
                                isStaging = false
                            }
                        }
                        .disabled(createTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isStaging)
                    }
                }
        }
        .presentationDetents([.medium])
    }

    private var relationSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text("A visual link stays on this device. A predicate link stages a canonical proposal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("https://schema.org/knows", text: $relationPredicate)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Button("Visual only") { addRelation(predicate: nil) }
                    Button(isStaging ? "Staging…" : "Stage data link") {
                        let subjects = selectedSubjects.sorted()
                        guard subjects.count == 2 else { return }
                        let predicate = relationPredicate.trimmingCharacters(in: .whitespacesAndNewlines)
                        isStaging = true
                        Task {
                            if await onConnect(subjects[0], subjects[1], predicate) {
                                addRelation(predicate: predicate)
                            }
                            isStaging = false
                        }
                    }
                    .disabled(isStaging || validPredicate == false)
                }
            }
            .navigationTitle("Connect Subjects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { activeSheet = nil } }
            }
        }
        .presentationDetents([.medium])
    }

    private var validPredicate: Bool {
        guard let url = URL(string: relationPredicate.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return url.scheme == "http" || url.scheme == "https"
    }
}

@MainActor
final class WhiteboardLayoutController: ObservableObject {
    @Published var layout = StructuredViewStateV1.defaultValue(documentURI: "about:blank").whiteboard

    var nodes: [StructuredViewStateV1.WhiteboardState.Node] { layout.nodes }

    func synchronize(_ value: StructuredViewStateV1.WhiteboardState) {
        if layout != value { layout = value }
    }

    func preview(_ value: StructuredViewStateV1.WhiteboardState) {
        layout = value
    }

    func commitPreview(
        undoFrom previous: StructuredViewStateV1.WhiteboardState,
        undoManager: UndoManager?,
        actionName: String
    ) {
        replace(layout, undoFrom: previous, undoManager: undoManager, actionName: actionName)
    }

    func replace(
        _ next: StructuredViewStateV1.WhiteboardState,
        undoFrom previous: StructuredViewStateV1.WhiteboardState,
        undoManager: UndoManager?,
        actionName: String
    ) {
        layout = next
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            target.replace(
                previous,
                undoFrom: next,
                undoManager: undoManager,
                actionName: actionName
            )
        }
        undoManager.setActionName(actionName)
    }

    func undo(using manager: UndoManager?) { manager?.undo() }
    func redo(using manager: UndoManager?) { manager?.redo() }
}

private struct StructuredCellEditorTarget: Identifiable {
    let subject: FilesRdfTerm
    let predicate: String
    let previousValues: [FilesRdfTerm]
    let valueKind: FilesStructuredValueKind

    var id: String { "\(subject.lexicalValue)\u{1f}\(predicate)" }
}

private struct StructuredCellEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let target: StructuredCellEditorTarget
    let onSave: ([String], String) async -> Void

    @State private var value = ""
    @State private var reason = ""
    @State private var validationMessage: String?
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Field") {
                    LabeledContent("Subject", value: shortName(target.subject.lexicalValue))
                    LabeledContent("Predicate", value: shortName(target.predicate))
                    LabeledContent("Type", value: target.valueKind.rawValue.capitalized)
                }
                Section("Value") {
                    if target.valueKind == .boolean {
                        Picker("Boolean", selection: $value) {
                            Text("True").tag("true")
                            Text("False").tag("false")
                        }
                        .pickerStyle(.segmented)
                    } else {
                        TextField(target.valueKind == .relation ? "https://…" : "Value", text: $value, axis: .vertical)
                            .keyboardType(target.valueKind == .number ? .decimalPad : .default)
                            .textInputAutocapitalization(target.valueKind == .relation ? .never : .sentences)
                    }
                    Text("Separate multiple values with a new line.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Reason") {
                    TextField("Why is this change needed?", text: $reason, axis: .vertical)
                }
                if let validationMessage {
                    Section { Text(validationMessage).foregroundStyle(.orange) }
                }
            }
            .navigationTitle("Edit Structured Value")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Propose") { Task { await save() } }
                        .disabled(isSaving)
                }
            }
            .onAppear {
                value = target.previousValues.map(\.lexicalValue).joined(separator: "\n")
                if target.valueKind == .boolean, value != "false" { value = "true" }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() async {
        let values = value.split(whereSeparator: \.isNewline).map(String.init)
        if target.valueKind == .number, values.contains(where: { Double($0) == nil }) {
            validationMessage = "Enter a valid number on each line."
            return
        }
        if target.valueKind == .relation, values.contains(where: { URL(string: $0)?.scheme == nil }) {
            validationMessage = "Relations must be absolute URIs."
            return
        }
        if target.valueKind == .date, values.contains(where: { ISO8601DateFormatter().date(from: $0) == nil }) {
            validationMessage = "Dates must use ISO 8601 format."
            return
        }
        isSaving = true
        await onSave(values, reason)
        isSaving = false
        dismiss()
    }
}

private func shortName(_ value: String) -> String {
    let decoded = value.removingPercentEncoding ?? value
    if let fragment = decoded.split(separator: "#").last, fragment.isEmpty == false {
        return String(fragment)
    }
    return decoded.split(separator: "/").last.map(String.init) ?? decoded
}
