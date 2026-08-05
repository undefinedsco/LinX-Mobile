import SwiftUI

struct RootView: View {
    @ObservedObject var authController: AuthSessionController
    @ObservedObject var chatModel: ChatExperienceModel
    @ObservedObject var filesModel: FilesExperienceModel

    var body: some View {
        Group {
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-LinXFilesUITest") {
                authenticatedContent
            } else {
                sessionContent
            }
#else
            sessionContent
#endif
        }
        .tint(Color(red: 0.07, green: 0.46, blue: 0.41))
        .onChange(of: authController.phase) { _, phase in
            if phase == .unauthenticated {
                resetExperiences()
            }
        }
    }

    @ViewBuilder
    private var sessionContent: some View {
        switch authController.phase {
        case .launching:
            ProgressView("Preparing LinX…")
                .task {
                    await authController.restore()
                }
        case .unauthenticated:
            LoginView(
                isBusy: false,
                errorMessage: authController.lastErrorMessage,
                onLogin: {
                    Task {
                        resetExperiences()
                        await authController.login()
                    }
                }
            )
        case .authenticating:
            LoginView(
                isBusy: true,
                errorMessage: authController.lastErrorMessage,
                onLogin: {}
            )
        case .selectingStorage:
            StorageSelectionView(
                candidates: authController.session?.storageCandidates ?? [],
                errorMessage: authController.lastErrorMessage,
                onSelect: authController.selectStorage,
                onRetry: {
                    Task { await authController.retryStorageDiscovery() }
                },
                onLogout: logout
            )
        case .authenticated:
            authenticatedContent
        }
    }

    private var authenticatedContent: some View {
        AuthenticatedScene(
            chatModel: chatModel,
            filesModel: filesModel,
            onLogout: logout
        )
    }

    private func logout() {
        resetExperiences()
        authController.logout()
    }

    private func resetExperiences() {
        chatModel.resetForLogout()
        filesModel.resetForLogout()
    }
}

private struct StorageSelectionView: View {
    let candidates: [String]
    let errorMessage: String?
    let onSelect: (String) -> Void
    let onRetry: () -> Void
    let onLogout: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Choose Storage", systemImage: "externaldrive.connected.to.line.below")
                            .font(.title2.bold())
                        Text("LinX found more than one storage location for this WebID. Choose the canonical Pod used by Files and Chat.")
                            .foregroundStyle(.secondary)
                    }
                    .listRowInsets(EdgeInsets(top: 18, leading: 20, bottom: 18, trailing: 20))
                }

                if candidates.isEmpty == false {
                    Section("Storage locations") {
                        ForEach(candidates, id: \.self) { candidate in
                            Button {
                                onSelect(candidate)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "externaldrive.fill")
                                        .foregroundStyle(LinxChatPalette.accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(displayName(candidate))
                                            .font(.body.weight(.medium))
                                        Text(candidate)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.bold())
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("storage.option.\(candidate)")
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } footer: {
                        Text("The Pod root is read only from solid:storage. LinX will not guess it from the WebID path.")
                    }
                }

                Section {
                    Button("Check Again", action: onRetry)
                    Button("Sign Out", role: .destructive, action: onLogout)
                }
            }
            .navigationTitle("Storage")
        }
    }

    private func displayName(_ value: String) -> String {
        guard let url = URL(string: value) else { return value }
        if url.path == "/" || url.path.isEmpty { return url.host ?? value }
        return "\(url.host ?? "Pod")\(url.path)"
    }
}

private enum LinxPrimaryTab: Hashable {
    case chat
    case files
}

private struct AuthenticatedScene: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var chatModel: ChatExperienceModel
    @ObservedObject var filesModel: FilesExperienceModel
    let onLogout: () -> Void

    @State private var selection: LinxPrimaryTab = .chat

    var body: some View {
        TabView(selection: $selection) {
            ChatScene(viewModel: chatModel, onLogout: onLogout)
                .task {
                    if chatModel.needsBootstrap {
                        await chatModel.bootstrapIfNeeded()
                    }
                }
                .overlay {
                    if chatModel.isBootstrapping {
                        ProgressView("Syncing your Pod…")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                    }
                }
                .tabItem {
                    Label("Chat", systemImage: "message")
                }
                .tag(LinxPrimaryTab.chat)

            FilesScene(viewModel: filesModel)
                .tabItem {
                    Label("Files", systemImage: "folder")
                }
                .tag(LinxPrimaryTab.files)
        }
        .task {
            filesModel.updateChatContext(workspaceURI: chatModel.selectedThread?.workspace)
            filesModel.setFilesVisible(selection == .files && scenePhase == .active)
        }
        .onChange(of: chatModel.selectedThread) { _, thread in
            filesModel.updateChatContext(workspaceURI: thread?.workspace)
        }
        .onChange(of: selection) { _, value in
            filesModel.setFilesVisible(value == .files && scenePhase == .active)
        }
        .onChange(of: scenePhase) { _, value in
            filesModel.setFilesVisible(selection == .files && value == .active)
        }
        .onDisappear {
            filesModel.setFilesVisible(false)
        }
    }
}
