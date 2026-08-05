import SwiftUI
import UndefinedsModels

struct FilesPendingChangesView: View {
    @ObservedObject var viewModel: FilesExperienceModel

    @State private var proposals: [FilesProposal] = []
    @State private var isLoading = true
    @State private var activeProposalID: String?
    @State private var proposalToReject: FilesProposal?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading, proposals.isEmpty {
                ProgressView("Loading pending changes…")
            } else if proposals.isEmpty {
                ContentUnavailableView {
                    Label("No Pending Changes", systemImage: "checkmark.circle")
                } description: {
                    Text("Structured, vocabulary, source, access and AI proposals awaiting review appear here.")
                } actions: {
                    Button("Refresh") { Task { await load() } }
                }
            } else {
                List(proposals, id: \.id) { proposal in
                    proposalRow(proposal)
                }
                .listStyle(.insetGrouped)
                .refreshable { await load() }
            }
        }
        .navigationTitle("Pending Changes")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let errorMessage {
                HStack(spacing: 10) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Dismiss") { self.errorMessage = nil }
                        .font(.footnote.weight(.semibold))
                }
                .padding(12)
                .background(.thinMaterial)
            }
        }
        .task { await load() }
        .onChange(of: viewModel.approvalInvalidationVersion) { _, _ in
            Task { await load() }
        }
        .alert(
            "Reject this change?",
            isPresented: Binding(
                get: { proposalToReject != nil },
                set: { if $0 == false { proposalToReject = nil } }
            ),
            presenting: proposalToReject
        ) { proposal in
            Button("Reject", role: .destructive) {
                Task { await reject(proposal) }
            }
            Button("Cancel", role: .cancel) { proposalToReject = nil }
        } message: { _ in
            Text("The canonical Resource will not be changed. An Approval, Audit and Inbox decision will be recorded.")
        }
    }

    private func proposalRow(_ proposal: FilesProposal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol(for: proposal))
                    .font(.title3)
                    .foregroundStyle(LinxChatPalette.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title(for: proposal))
                            .font(.headline)
                        Spacer()
                        Text("#\(proposal.sequence)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(proposal.targetURI)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Text(summary(for: proposal))
                        .font(.subheadline)
                }
            }

            if isReviewOnly(proposal) {
                Label("ACP/ACR is review-only; approval records the decision without applying a policy write.", systemImage: "eye.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Button {
                    Task { await approve(proposal) }
                } label: {
                    Label(activeProposalID == proposal.id ? "Applying…" : "Approve", systemImage: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(activeProposalID != nil)

                Button(role: .destructive) {
                    proposalToReject = proposal
                } label: {
                    Label("Reject", systemImage: "xmark")
                }
                .buttonStyle(.bordered)
                .disabled(activeProposalID != nil)

                Spacer()

                ShareLink(item: proposal.proposalResourceUri) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share proposal URI")
            }
        }
        .padding(.vertical, 6)
    }

    private func load() async {
        guard let service = viewModel.proposalService else {
            isLoading = false
            errorMessage = "Pending Changes services are unavailable."
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            proposals = try await service.list()
            await viewModel.refreshPendingProposalCount()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func approve(_ proposal: FilesProposal) async {
        guard let service = viewModel.proposalService else { return }
        activeProposalID = proposal.id
        errorMessage = nil
        do {
            let result = try await service.approve(proposal)
            switch result.status {
            case .applied:
                viewModel.statusMessage = "Proposal approved and applied."
            case .reviewed:
                viewModel.statusMessage = "Proposal reviewed; this access provider requires manual application."
            case .partiallyApplied:
                viewModel.statusMessage = "Proposal partially applied; review the recorded operation failures."
            case .failed:
                viewModel.statusMessage = "Proposal failed; the decision and failure details were recorded."
            }
            viewModel.invalidateApprovalCaches()
            await load()
            await viewModel.refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
        activeProposalID = nil
    }

    private func reject(_ proposal: FilesProposal) async {
        guard let service = viewModel.proposalService else { return }
        proposalToReject = nil
        activeProposalID = proposal.id
        errorMessage = nil
        do {
            try await service.reject(proposal)
            viewModel.statusMessage = "Proposal rejected; the canonical Resource was not changed."
            viewModel.invalidateApprovalCaches()
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
        activeProposalID = nil
    }

    private func title(for proposal: FilesProposal) -> String {
        switch proposal {
        case .structured: "Structured Cell Change"
        case .vocab: "Vocabulary Change"
        case .source: "Source Update"
        case .access: "Access Request"
        case .ai: "AI Change"
        }
    }

    private func symbol(for proposal: FilesProposal) -> String {
        switch proposal {
        case .structured: "tablecells"
        case .vocab: "character.book.closed.fill"
        case .source: "link"
        case .access: "lock.shield.fill"
        case .ai: "sparkles"
        }
    }

    private func summary(for proposal: FilesProposal) -> String {
        switch proposal {
        case .structured(let value):
            "\(shortName(value.subject)) · \(shortName(value.predicate)): \(value.previousValues.joined(separator: ", ")) → \(value.nextValues.joined(separator: ", "))"
        case .vocab(let value):
            "Create \(value.termKind) “\(value.label)” in the shared vocabulary."
        case .source(let value):
            value.summary
        case .access(let value):
            "\(value.role.capitalized) access for \(value.audience): \(value.modes.joined(separator: ", "))."
        case .ai(let value):
            value.summary
        }
    }

    private func isReviewOnly(_ proposal: FilesProposal) -> Bool {
        guard case .access(let value) = proposal else { return false }
        return value.provider == "acr" || value.provider == "unknown"
    }

    private func shortName(_ value: String) -> String {
        let decoded = value.removingPercentEncoding ?? value
        if let fragment = decoded.split(separator: "#").last, fragment.isEmpty == false {
            return String(fragment)
        }
        return decoded.split(separator: "/").last.map(String.init) ?? decoded
    }
}
