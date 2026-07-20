import SwiftUI

@main
struct LinXAppleApp: App {
    @StateObject private var authController: AuthSessionController
    @StateObject private var chatModel: ChatExperienceModel
    @StateObject private var filesModel: FilesExperienceModel

    init() {
        let authController = AuthSessionController()
        _authController = StateObject(wrappedValue: authController)
        _chatModel = StateObject(wrappedValue: ChatExperienceModel(authController: authController))
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LinXFilesUITest") {
            let scenarioName = ProcessInfo.processInfo.environment["LINX_FILES_SCENARIO"] ?? "populated"
            let scenario = FakePodFileRepository.Scenario(rawValue: scenarioName) ?? .populated
            _filesModel = StateObject(
                wrappedValue: FilesExperienceModel(repository: FakePodFileRepository(scenario: scenario))
            )
        } else {
            _filesModel = StateObject(wrappedValue: FilesExperienceModel(authController: authController))
        }
#else
        _filesModel = StateObject(wrappedValue: FilesExperienceModel(authController: authController))
#endif
    }

    var body: some Scene {
        WindowGroup {
            RootView(
                authController: authController,
                chatModel: chatModel,
                filesModel: filesModel
            )
                .onOpenURL { url in
                    authController.handleRedirect(url: url)
                }
        }
    }
}
