import SwiftUI
import UndefinedsModels

struct FilesSidecarInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: FilesExperienceModel
    let source: URL

    @State private var snapshot: FilesSidecarSnapshot?
    @State private var draft = FilesAccessRequestDraft()
    @State private var isLoading = true
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var showsRawMeta = false
    @State private var showsRawAccess = false

    var body: some View {
        NavigationStack {
            Group {
                if isLoading, snapshot == nil {
                    ProgressView("Loading sidecars…")
                } else if let snapshot {
                    Form {
                        ownerSection(snapshot)
                        metaSection(snapshot)
                        accessSection(snapshot)
                        requestSection(snapshot)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Sidecars Unavailable", systemImage: "sidebar.right")
                    } description: {
                        Text(errorMessage ?? "The Pod did not expose sidecar information.")
                    } actions: {
                        Button("Try Again") { Task { await load() } }
                    }
                }
            }
            .navigationTitle("Resource Inspector")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: source) { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private func ownerSection(_ snapshot: FilesSidecarSnapshot) -> some View {
        Section("Owner") {
            LabeledContent("Resource") {
                Text(snapshot.ownerURI)
                    .font(.caption)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
            if let wacAllow = snapshot.wacAllow {
                LabeledContent("WAC-Allow") {
                    Text(wacAllow)
                        .font(.caption)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func metaSection(_ snapshot: FilesSidecarSnapshot) -> some View {
        Section("Metadata (.meta)") {
            sidecarSourceRow(
                label: "Actual source",
                document: snapshot.actualMeta,
                fallbackURI: snapshot.canonicalSidecars.metaUri
            )
            if let content = snapshot.actualMeta.content {
                let projection = FilesStructuredResource.project(
                    documentURI: snapshot.actualMeta.uri,
                    source: content,
                    mimeType: snapshot.actualMeta.mimeType
                )
                ForEach(Array(projection.rows.prefix(8)), id: \.subject.lexicalValue) { row in
                    ForEach(row.cells.filter { isUserMetadataPredicate($0.predicate) }.prefix(12), id: \.predicate) { cell in
                        LabeledContent(shortName(cell.predicate)) {
                            Text(cell.values.map(\.lexicalValue).joined(separator: ", "))
                                .font(.caption)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                }
                DisclosureGroup("Raw metadata", isExpanded: $showsRawMeta) {
                    Text(content)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func accessSection(_ snapshot: FilesSidecarSnapshot) -> some View {
        Section("Access Provider & Source") {
            if let active = snapshot.activeAccessSource {
                LabeledContent("Active provider", value: active.provider.rawValue.uppercased())
                LabeledContent("Inheritance", value: active.inheritance == .direct ? "Direct" : "Inherited / candidate")
                LabeledContent("Policy") {
                    Text(active.uri)
                        .font(.caption)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            } else {
                Label("The Pod did not link an active ACL/ACR source.", systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
            }

            sidecarSourceRow(label: "ACL candidate", document: snapshot.acl, fallbackURI: snapshot.canonicalSidecars.aclUri)
            sidecarSourceRow(label: "ACR candidate", document: snapshot.acr, fallbackURI: snapshot.canonicalSidecars.acrUri)

            if let active = activeDocument(snapshot), let content = active.content {
                DisclosureGroup("Raw policy source", isExpanded: $showsRawAccess) {
                    Text(content)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func requestSection(_ snapshot: FilesSidecarSnapshot) -> some View {
        Section {
            Picker("Audience", selection: $draft.audience) {
                ForEach(FilesAccessRequestDraft.Audience.allCases) { audience in
                    Text(audience.label).tag(audience)
                }
            }
            if draft.audience == .agent {
                TextField("https://agent.example/profile#me", text: $draft.agentWebID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            }
            Picker("Role", selection: $draft.role) {
                ForEach(FilesAccessRequestDraft.Role.allCases) { role in
                    Text(role.label).tag(role)
                }
            }
            LabeledContent("Modes", value: draft.role.modes.joined(separator: ", "))
            TextField("Reason", text: $draft.reason, axis: .vertical)

            if targetProvider(snapshot) == .acr {
                Label("ACR/ACP requests are recorded for review only and are never presented as automatically applied.", systemImage: "eye.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button {
                Task { await submit(snapshot) }
            } label: {
                Label(isSubmitting ? "Creating Request…" : "Create Access Request", systemImage: "lock.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSubmitting || isDraftInvalid)
        } header: {
            Text("Request Access Change")
        } footer: {
            Text("This creates an immutable Access proposal. The canonical ACL changes only after explicit approval; ACR remains review-only.")
        }
    }

    private func sidecarSourceRow(
        label: String,
        document: FilesSidecarDocument,
        fallbackURI: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text(existenceLabel(document.existence))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(existenceColor(document.existence))
            }
            Text(document.uri.isEmpty ? fallbackURI : document.uri)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var isDraftInvalid: Bool {
        if draft.audience != .agent { return false }
        guard let url = URL(string: draft.agentWebID.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return true
        }
        return url.scheme != "https" && url.scheme != "http"
    }

    private func load() async {
        guard let service = viewModel.sidecarService else {
            isLoading = false
            errorMessage = "Sidecar services are unavailable."
            return
        }
        isLoading = true
        errorMessage = nil
        let entry = viewModel.entry(for: source) ?? PodFileEntry(
            url: source,
            podRootURL: viewModel.rootURL
        )
        do {
            snapshot = try await service.load(entry)
        } catch is CancellationError {
            return
        } catch {
            snapshot = nil
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func submit(_ snapshot: FilesSidecarSnapshot) async {
        guard let service = viewModel.sidecarService else { return }
        isSubmitting = true
        errorMessage = nil
        do {
            _ = try await service.stageAccessRequest(snapshot: snapshot, draft: draft)
            await viewModel.refreshPendingProposalCount()
            viewModel.statusMessage = "Access request added to Pending Changes."
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        isSubmitting = false
    }

    private func activeDocument(_ snapshot: FilesSidecarSnapshot) -> FilesSidecarDocument? {
        guard let source = snapshot.activeAccessSource else { return nil }
        if source.uri == snapshot.acl.uri { return snapshot.acl }
        if source.uri == snapshot.acr.uri { return snapshot.acr }
        return nil
    }

    private func targetProvider(_ snapshot: FilesSidecarSnapshot) -> FilesAccessSource.Provider {
        if let active = snapshot.activeAccessSource, active.inheritance == .direct {
            return active.provider
        }
        if snapshot.activeAccessSource?.provider == .acr { return .acr }
        if case .exists = snapshot.acr.existence { return .acr }
        return .acl
    }

    private func existenceLabel(_ value: FilesSidecarExistence) -> String {
        switch value {
        case .exists: "Available"
        case .missing: "Missing"
        case .inaccessible: "Inaccessible"
        case .unknown(let status): status.map { "HTTP \($0)" } ?? "Unknown"
        }
    }

    private func existenceColor(_ value: FilesSidecarExistence) -> Color {
        switch value {
        case .exists: LinxChatPalette.accent
        case .missing: .secondary
        case .inaccessible, .unknown: .orange
        }
    }

    private func isUserMetadataPredicate(_ value: String) -> Bool {
        let normalized = value.lowercased()
        return normalized != "http://www.w3.org/1999/02/22-rdf-syntax-ns#type"
            && normalized.contains("w3id.org/solid/acp") == false
            && normalized.range(
                of: #"(?:#|/)(?:modified|mtime|size|format|preferrednamespaceprefix)$"#,
                options: .regularExpression
            ) == nil
    }

    private func shortName(_ value: String) -> String {
        value.split(separator: "#").last?
            .split(separator: "/").last.map(String.init) ?? value
    }
}
