import Foundation
import UndefinedsModels

@MainActor
final class FilesStructuredViewStateStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load(webID: String, documentURI: String) -> StructuredViewStateV1 {
        let key = StructuredViewStateStorage.key(webID: webID, documentURI: documentURI)
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(StructuredViewStateV1.self, from: data),
              value.version == 1,
              value.documentUri == documentURI
        else { return .defaultValue(documentURI: documentURI) }
        return value
    }

    func save(_ value: StructuredViewStateV1, webID: String) {
        guard value.version == 1, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: StructuredViewStateStorage.key(
            webID: webID,
            documentURI: value.documentUri
        ))
    }
}

@MainActor
final class FilesSceneStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load(webID: String, fallbackContainerURI: String) -> FilesSceneTarget? {
        guard let data = defaults.data(forKey: FilesSceneStorage.key(webID: webID)) else { return nil }
        return FilesContractURI.restoreSceneTarget(data: data, fallbackContainerURI: fallbackContainerURI)
    }

    func save(_ target: FilesSceneTarget, webID: String) {
        guard let data = try? JSONEncoder().encode(target) else { return }
        defaults.set(data, forKey: FilesSceneStorage.key(webID: webID))
    }

    func clear(webID: String) {
        defaults.removeObject(forKey: FilesSceneStorage.key(webID: webID))
    }
}
