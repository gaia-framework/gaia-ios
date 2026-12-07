# GaiaSDK for Apple platforms

The Apple app and external Swift clients use the same source package. The package product and import are both `GaiaSDK`. It supports iOS 18.6 and macOS 14 or later and has no third-party dependencies. The app uses a local package reference to the repository root so a change to an API contract and its consumer can be reviewed in one pull request.

The language-model catalog requests the expanded v1 representation. Check `model.inputModalities?.contains("video") == true` before offering MP4 input. Older servers can return ordinary JSON and omit the modality. In the app, choose **+ → Attach MP4** to add a clip from Files when the model accepts video. In a chat without an assigned assistant, use **Choose model** in the same menu or open **Chat settings → Model**. Switching to a text-only model keeps the prompt and clip in the composer. Switch back to a video-capable model or remove the clip to send.

On servers with Watchers enabled, use `gaia.watchers.list()` to load the current account’s watchers and `gaia.watchers.history(id:)` for recent checks and delivery results. The same client supports creating, editing, pausing, resuming, and deleting watchers.

In the app, open a completed watcher and choose **Watch again** to review its settings. **Create watcher** starts a separate watcher with a quiet first check. The completed watcher retains its history.

## Use it

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/gaia-framework/gaia-ios.git`, and add the **GaiaSDK** product to your target. Choose **Exact Version** and enter `0.8.0` to use the first stable SDK. For local development, choose **Add Local** and select the checkout instead.

In a Swift package manifest, add the dependency below and include `.product(name: "GaiaSDK", package: "gaia-ios")` in the dependencies of the target that imports it.

```swift
.package(url: "https://github.com/gaia-framework/gaia-ios.git", exact: "0.8.0")
```

```swift
import Foundation
import GaiaSDK

func loadProjects(apiEndpoint: URL, accessToken: String) async throws -> [GaiaProject] {
    let gaia = GaiaClient(endpoint: apiEndpoint) { _ in accessToken }
    return try await gaia.projects.list()
}
```

Call `try await GaiaServer.discover("gaia.example")` and pass its `api` URL, including its path (for example, `https://gaia.example/api/v1`). The credential closure is called for each authenticated request. Applications own server selection, sign-in, token storage, refresh and sign-out. Create a client for each selected deployment. The GAIA app also supplies its account-generation check to reject in-flight responses after a sign-out or server switch. If injecting a custom URLSession, supply equivalent cookie, cache and redirect policies. By default the SDK uses an isolated session and declines redirects.

The typed clients cover Account Access, speech synthesis and transcription, chat, models, notifications, the media library, voice sessions, workspace integrations, personal MCP accounts and remote endpoints, runs, conversations, subagents, assistants, users, tasks, projects, computers, connected devices, realtime media, memories, prompts and tools. Use `runs.readEvents(runId:after:receive:)` to consume the same event stream as the app, resume from a sequence, or stop on approval. For other API routes use `requestJSON`, `requestVoid`, `request` or `openStream`. SwiftUI views, local Keychain storage, interactive browser returns, notification registration, desktop rendering and microphone access belong to the app. Developing the package requires no signing configuration. Run `swift test` on macOS, and run the app’s Xcode suite for changes used by the app.

## Backend contract coverage

Use the typed clients for common tasks. For example, `computers.list(cursor:limit:)` returns one page, `computers.inventory()` follows all pages, and `computers.createComputer(name:profile:)` returns the server-created Computer. `embeddings` supports vector search and creation, document uploads and downloads, project moves, retries, and knowledge imports.

For additional HTTP operations, `GaiaOperation` exposes the backend operation ID, HTTP method, and named path parameters. Pass the operation to the same client used for discovery and authentication. Supply any required body, headers, and query items described by your backend version. Use `perform` for buffered responses and `stream` for event streams and large downloads.

```swift
let links = try GaiaOperation.listDeviceConnections(deviceId: deviceID)
let (data, response) = try await gaia.perform(links)
```

For an API-key-only SDK client, use `GaiaClient(endpoint: apiURL, apiKey: key)`. Each generated operation declares which credentials it accepts. A client with a bearer-token provider keeps its signed-in user identity and requires a new sign-in when that token is missing on an authenticated request. Public OAuth token exchange and revocation expect form-encoded bodies. Redirect-only integration entry points open in a browser.

The generated catalog covers GAIA bearer-session operations in the user-facing API families and selected public client operations. Backend administration, code-review administration, device-worker credentials, and provider/browser callbacks have their own consumers. Interactive login and Account Access still use the hosted browser flow. Operation descriptors cover HTTP methods and paths. Typed response models and higher-level conveniences are provided separately by each Swift client.

To update or verify the catalog, run the backend’s `openapi:generate` script in `packages/backend-core`, then run the following from this repository with Python 3.9 or later. Review the generated diff before publishing a new SDK version.

```sh
python3 scripts/generate-sdk-operations.py /path/to/gaia-framework/packages/backend-core/build/openapi/openapi.json
python3 scripts/generate-sdk-operations.py --check /path/to/gaia-framework/packages/backend-core/build/openapi/openapi.json
swift test
bash scripts/test-swift-sdk-consumer.sh
```

## Versions and publishing

| What ships | Authoritative version | How it is distributed |
| --- | --- | --- |
| Overall GAIA Apple release | GitVersion on the release or hotfix merge | GitHub Release tagged `apple-vX.Y.Z`, with the app/build and SDK versions in its notes |
| Apple app and widget | `Gaia/Configs/AppVersion.xcconfig` (`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`) | Xcode archive and normal Apple distribution |
| GaiaSDK | `SDK_VERSION` | Plain Git SemVer tag, such as `0.8.0` or `0.8.0-rc.7`, resolved by Swift Package Manager |

Use a same-repository `release/X.Y.Z` or `hotfix/X.Y.Z` branch for an overall release. Use a **merge commit** into main so the workflow can verify the reviewed branch. Release branch pushes create an SDK release candidate when the package changes. The merge creates the overall GitHub Release and claims the stable SDK tag if due. A UI-only release can reuse the current SDK version. Edit the one-line `SDK_VERSION` file at the repository root. The manifest’s `swift-tools-version` selects the Swift toolchain, while the Git tag selects the version consumers install. Bump `SDK_VERSION` when package sources or the manifest change after a stable SDK tag. Feature PRs do not create releases. No workflow uploads the app to Apple.

SwiftPM reads the manifest from the tagged Git revision. Publish the SDK tag in the repository consumers use as their package URL. Reserve plain and v-prefixed SemVer tags for the SDK. Use the `apple-v` prefix for overall releases.

See [Apple’s package publishing guide](https://developer.apple.com/documentation/xcode/publishing-a-swift-package-with-xcode) and [Swift Package Index submissions](https://swiftpackageindex.com/add-a-package).
