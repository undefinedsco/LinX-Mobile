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

private enum LinxPrimaryTab: Hashable {
    case chat
    case files
}

private struct AuthenticatedScene: View {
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
    }
}
