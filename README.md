# LinX Mobile

LinX Mobile is a multi-surface mobile repository. The repository currently has
two distinct app surfaces:

- `LinXMobile`: a React Native app at the repository root with iOS and Android
  native shells.
- `LinXApple`: a standalone native SwiftUI iOS app under `apple/` with the main
  product logic implemented today.

The React Native surface provides shared OIDC authentication, Pod-backed Chat,
and a native-backed Files manager. The native Apple surface remains a separate
SwiftUI implementation.

## Repository Layout

```text
.
|-- App.tsx                         # React Native root component
|-- index.js                        # React Native AppRegistry entry
|-- package.json                    # React Native scripts and JS dependencies
|-- src/                            # Reserved React Native feature modules
|-- ios/                            # React Native iOS host app
|-- android/                        # React Native Android host app
|-- __tests__/                      # React Native Jest tests
`-- apple/                          # Standalone native SwiftUI iOS app
    |-- project.yml                 # XcodeGen project source
    |-- LinXApple.xcodeproj         # Generated Xcode project
    |-- LinXApple/
    |   |-- Resources/
    |   `-- Sources/
    |       |-- AppCore/
    |       |-- Auth/
    |       |-- ChatUI/
    |       |-- PodData/
    |       `-- Runtime/
    |-- LinXAppleTests/
    `-- LinXAppleUITests/
```

## Key Technologies

### React Native Surface

- React Native `0.85.3`
- React `19.2.3`
- TypeScript
- Metro
- Jest
- Hermes enabled
- React Native New Architecture enabled
- React Navigation 7 bottom tabs and native stacks
- React Native Documents picker and system viewer
- App-local `PodFileTransfer` TurboModule
- CocoaPods for the React Native iOS host
- Kotlin and Gradle for the Android host

### Native Apple Surface

- SwiftUI
- Swift 6
- Strict Swift Concurrency set to `complete`
- iOS 17 deployment target
- XcodeGen
- Swift Package Manager
- AppAuth for OIDC authorization code + PKCE
- Keychain Services for secure session persistence
- URLSession with async/await
- Exyte Chat for chat UI
- SwiftOpenAI for OpenAI-compatible runtime calls
- MarkdownView for assistant markdown rendering
- RDF Turtle resources and SPARQL for Pod-backed chat storage

## React Native App

The React Native app starts from:

- `index.js`
- `App.tsx`

After login, the app opens on Chat and exposes Files as the second bottom tab.
Both features share one authentication controller and Pod client. Logging out
cancels feature work, clears in-memory state, and removes protected transfer
cache files.

Files is organized under `src/linx/files`:

```text
files/
|-- domain/       # URL/name rules, content classification, errors, sorting
|-- data/         # Pod repository and authenticated transports
|-- native/       # TurboModule codegen contract and JS validation
|-- platform/     # system document picker, preview, and export
|-- state/        # directory and operation state
`-- ui/           # browser, detail, editor, and destination picker
```

The repository reads real xpod resources directly. It does not use a server
proxy or local fake list. Directory listings load direct children, hide
`.meta`/`.acl`/`.acr`, and progressively enrich rows with bounded HEAD
requests. Text, Markdown, and non-JSON-LD JSON files up to 5 MiB can be edited
with ETag conflict protection. Binary data is streamed through the native
module instead of being accumulated in JavaScript memory.

## Native iOS App

The native iOS app under `apple/` is organized by feature and infrastructure
boundary.

```text
apple/LinXApple/Sources
|-- AppCore
|-- Auth
|-- ChatUI
|-- PodData
`-- Runtime
```

### AppCore

Owns app startup, route selection, shared domain models, constants, and small
platform helpers.

Important files:

- `LinXAppleApp.swift`: SwiftUI `@main` app entry.
- `RootView.swift`: switches between launching, login, and chat states.
- `DomainModels.swift`: launch phase, message models, thread models, errors.
- `AppConstants.swift`: issuer URL, runtime URL, redirect URL, default model,
  default chat ID, and agent identity.

### Auth

Owns OIDC authentication and secure session storage.

Flow:

```text
OIDC discovery
--> dynamic client registration
--> authorization code + PKCE via AppAuth
--> ID token WebID extraction
--> OIDAuthState + metadata persisted in Keychain
--> authenticated app phase
```

Important files:

- `AuthSessionController.swift`: main auth state machine.
- `OIDCDiscoveryClient.swift`: loads OIDC discovery metadata.
- `DynamicClientRegistrar.swift`: registers a public native client.
- `PKCECoordinator.swift`: builds the authorization request.
- `KeychainSessionStore.swift`: stores auth state and session metadata.
- `JWTUtilities.swift`: extracts WebID from `webid` or URL-shaped `sub`.

### ChatUI

Owns SwiftUI chat screens and the chat experience state model.

Important files:

- `ChatExperienceModel.swift`: coordinates bootstrap, thread loading, message
  sending, streaming updates, cancellation, retry, and repository writes.
- `ChatScene.swift`: hosts Exyte `ChatView`.
- `ThreadListView.swift`: shows existing chat threads.
- `LoginView.swift`: login screen.
- `AssistantMarkdownBubble.swift`: renders assistant markdown responses.
- `ExyteMessageAdapter.swift`: maps domain messages into Exyte messages.

### PodData

Owns the Pod-backed storage model.

Storage shape:

```text
{podBase}/.data/
|-- chat/
|   `-- cli-default/
|       |-- index.ttl
|       `-- yyyy/mm/dd/messages.ttl
`-- agents/
    `-- linx-cli-assistant.ttl
```

Important files:

- `PodBootstrapper.swift`: creates required containers and seed resources.
- `PodStoragePaths.swift`: resolves Pod URLs and resource paths from WebID.
- `PodSPARQLClient.swift`: sends authorized HEAD, PUT, PATCH, and SPARQL query
  requests.
- `PodSPARQLBuilder.swift`: builds Turtle and SPARQL update/query strings.
- `PodChatRepository.swift`: repository API for chat threads and messages.

### Runtime

Owns model catalog lookup and chat completion calls.

Important files:

- `LinxModelCatalogClient.swift`: fetches `/v1/models` and prefers
  `linx-lite` when available.
- `LinxOpenAIChatService.swift`: streams chat completions through the LinX
  OpenAI-compatible runtime and falls back to a non-streaming completion when
  streaming fails.

## Main Native Flow

```text
LinXAppleApp
--> AuthSessionController.restore()
--> ChatExperienceModel.bootstrapIfNeeded()
--> PodBootstrapper.bootstrap()
--> ChatScene
--> ChatExperienceModel.enqueueSend()
--> PodChatRepository append user message
--> PodChatRepository append assistant placeholder
--> LinxOpenAIChatService stream reply
--> ChatExperienceModel updates UI and patches Pod
```

## Setup

Install JavaScript dependencies without joining the parent Yarn workspace:

```sh
npm --prefix apps/mobile --workspaces=false install
```

Install iOS CocoaPods for the React Native host:

```sh
cd apps/mobile
bundle install
cd ios && bundle exec pod install
```

The app postinstall applies a narrow compatibility update to React Native
0.85.3's bundled Foojay resolver so its Gradle 9.3.1 wrapper can configure Java
toolchains.

Run the JavaScript and real-xpod gates:

```sh
npm --prefix apps/mobile --workspaces=false run typecheck
npm --prefix apps/mobile --workspaces=false run lint -- --max-warnings=0
npm --prefix apps/mobile --workspaces=false test -- --runInBand
npm --prefix apps/mobile --workspaces=false run test:files:xpod
```

Run Android unit tests and create a debug APK:

```sh
cd apps/mobile/android
./gradlew :app:testDebugUnitTest :app:assembleDebug
```

Generate the native Apple Xcode project after editing `apple/project.yml`:

```sh
cd apple
xcodegen generate
```

## Run

Start Metro:

```sh
npm start
```

Run React Native iOS:

```sh
npm run ios
```

Run React Native Android:

```sh
npm run android
```

Run the native Apple app:

```sh
open apple/LinXApple.xcodeproj
```

Then select the `LinXApple` scheme in Xcode and run on an iOS simulator or
device.

## Test

Run React Native tests:

```sh
npm test
```

Run native Apple unit tests from Xcode using the `LinXApple` scheme, or from the
command line:

```sh
xcodebuild test \
  -project apple/LinXApple.xcodeproj \
  -scheme LinXApple \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Development Notes

- Treat the React Native app and `apple/LinXApple` as separate app surfaces.
- Add cross-platform features under `src/` only when the feature is intended for
  the React Native app.
- Add native SwiftUI features under `apple/LinXApple/Sources`.
- Keep authentication code isolated in `Auth`.
- Keep Pod storage and SPARQL details isolated in `PodData`.
- Keep OpenAI-compatible runtime calls isolated in `Runtime`.
- Keep screen state and user interaction orchestration in `ChatUI`.
- Do not hardcode tokens or user-specific WebIDs.
- Preserve Swift 6 strict concurrency compatibility in the native Apple app.
