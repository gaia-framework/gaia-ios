# GaiaSDK for Apple platforms

The Apple app and external Swift clients use the same source package. The package product and import are both `GaiaSDK`. It supports iOS 18.6 and macOS 14 or later and has no third-party dependencies. The app uses a local package reference to the repository root so a change to an API contract and its consumer can be reviewed in one pull request.

The language-model catalog requests the expanded v1 representation. Check `model.inputModalities` for `video` or `audio` before offering each input. Older servers can return ordinary JSON and omit either modality. In the app, open **+** and choose **Attach MP4**, **Attach audio file**, or **Record audio**. Both file pickers support multiple selections.

Use `model.inputLimits` to check `maxAttachments` and any per-type limits (`maxImages`, `maxAudioFiles`, `maxVideos`). Saved references count toward both totals. Only inline data URLs count toward `maxInlineBytes`, including the prefix and Base64 padding. On older catalogs without limits, the app keeps the five-attachment and 24 MiB encoded limits for messages containing audio or video.

In a chat without an assigned assistant, use **+ → Choose model** or open **Chat settings → Model**. Switching to a model with different limits keeps your prompt and attachments. If a message no longer fits, switch back or remove attachments to send.

On servers with Watchers enabled, use `gaia.watchers.list()` to load the current account’s watchers and `gaia.watchers.history(id:)` for recent checks and delivery results. The same client supports creating, editing, pausing, resuming, and deleting watchers.

In the app, open a completed watcher and choose **Watch again** to review its settings. **Create watcher** starts a separate watcher with a quiet first check. The completed watcher retains its history.

## Sending audio and video

In either composer, use **+ → Attach audio file**, **Attach MP4**, or **Record audio**. Recording starts when microphone access is available. Tap **Stop recording** to listen before choosing **Attach recording**. Cancel discards the recording. Attachments upload when you send. An interrupted upload can be resumed by sending the draft again.

When the catalog provides `uploadPartBytes`, use the corresponding `maxAudioUploadBytes` or `maxVideoUploadBytes` as the per-file limit. Create a `PreparedMediaUpload(file:mimeType:maximumBytes:)` off the main actor while the picker grants access. The SDK stages a private copy, hashes each part with SHA-256 and uploads only missing parts. Pass the advertised part size unchanged. The SDK accepts up to 128 parts of at most 8 MiB each.

For local playback, call `try staged.makePlaybackCopy()` off the main actor. Each call returns a separate temporary file URL with an extension based on the MIME type. Remove the file with `FileManager.default.removeItem(at:)` when the player releases it, including after cancellation or failure. Releasing the last reference to `staged` removes the upload snapshot.

```swift
let receipt = try await gaia.media.uploadMedia(staged, partBytes: partBytes) { progress in
    // Update the UI during preparation, transfer and finalization.
}
let item = RunContentItem(type: receipt.type.rawValue, mediaId: receipt.id)
```

Keep each successful media ID when retrying a batch. Signed playback URLs can expire. To interrupt a transfer, cancel the surrounding Swift task. Retry with the same account, deployment, filename, MIME type, bytes and part size. The server can reuse confirmed parts while the upload remains available, even after relaunch and reselection.

For signed-in clients, pass a `captureSession` closure to `GaiaClient`. Have it record the current account and deployment and return a check that throws if either changes. Each resumable upload runs the same check after every credential lookup and response, stopping the transfer if a different account signs in.

For older catalogs with only `maxVideoUploadBytes`, use `PreparedVideoUpload` and `gaia.media.uploadVideo(_:)` for MP4. Smaller attachments can use inline data URLs.

The recorder respects `maxAudioRecordingSeconds`. The app checks known durations against `maxAudioDurationSeconds` per file and, on models with `audioSegmentSeconds`, across all new audio. The server verifies decoded audio size.

For one new recording on models with `audioSegmentSeconds`, use **Audio review → Time range** to set `CreateRunRequest.audioUnderstanding`. Enter a start of zero or later and a later end within the recording, up to 28,800 seconds. The complete file still uploads. GAIA automatically splits longer audio into segments. Reviewing more segments can cost more.

**Chat settings → Model → Fast mode** appears when `supportsFastMode` is true. Faster responses cost more. The app only includes `fastMode: true` when the user opts in for the selected model. Fast mode resets on sign-out.

## Reviewing video

Open **Video review** or **Media review** above the message. With one new MP4, **Full video** requests samples across the timeline. It can use more tokens and miss brief events. **Time range** accepts decimal seconds within the clip from 0 through 86,400, with the end after the start. These options apply only to that message. A range guides analysis and leaves the uploaded file intact.

**GAIA** (`.client`) extracts frames and audio for the model. Choosing the provider (`.server`) sends it a temporary copy of each included video, including earlier clips. The sheet shows the advertised expiry when available. A choice persists for that model during your signed-in session. The app shows a processing picker only when the catalog offers both options.

The **Video processing** section in chat settings controls the same preference. When a provider advertises `maxHostedVideoBytes`, the app checks that limit separately for each new video. GAIA replaces oversized videos in history with a note so the conversation can continue. If one is too large, choose GAIA processing when available or pick a smaller file. The app does not silently switch modes.

Use `model.videoUnderstanding` to discover supported execution and review modes. Set `CreateRunRequest.videoUnderstanding` in the initializer to pin the processing mode shown to the user, even when it matches the default. This applies to both new videos and included video history. On follow-ups, preserve an explicit processing choice even when the loaded messages contain no video. The server may include earlier messages. Omit these options for models without video processing and for new conversations without videos. Keep these options on the run and the GAIA media identifier on the message.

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

## Adaptive Identity

Open **Settings → GAIA Identity** for the signed-in user's built-in identity. Open an Assistant's detail page and choose **View identity** for its separate journal. Overview shows current tendencies. Changes shows when tendencies were added or withdrawn. Journal supports search and filters for destination, kind, author and the dates an experience occurred. Open an entry to see its source evidence, review revisions, or pin, correct, retire or forget it. Sharing a named Assistant's lesson with built-in GAIA requires confirmation and preserves its destination.

Use `client.adaptiveIdentity` with `.builtIn` or `.assistant(id)` from a signed-in session. Read settings before changing a mode and submit the returned revision. A concurrent edit returns a conflict. Fetch the current state before deciding whether to repeat your change. The server supplies the effective capability and learning flags, enforces Fresh and project scope, and admits eligible voice evidence.

The Overview also shows the last recorded reflection in Personal or the selected project. Open **Voice and Fresh chats** for the server's route-specific support for profile context, journal tools and learning from final speech. Fresh excludes all three. The iPhone app uses the managed Live Voice route and the realtime gateway. Select **View or edit instructions** in a named Assistant's Overview to change its authored personality independently of learned tendencies.

Read `removalImpact(for:entryId:)` before forgetting one entry. Omit the entry ID to preview the entire journal. The preview counts entries, dependent records and shared lessons. A reset covers all destinations for that identity, regardless of the selected filter.

Overview reports the reflection worker’s last check-in and the age of its oldest pending experience when the server supplies them. A stale check-in means processing may be delayed. The journal remains available.

Removal previews show which current tendencies would be affected. A scrollable review lists the named tendencies and warns when the server capped the list. Cancelling leaves the journal unchanged. Related evidence opens its own entry. The source conversation opens at the exact caller message when available, including messages before the initially visible history window.

The owner can always select Off to withdraw consent, including when a deployment disables identity after consent was granted. Check `settings.allows(_:)` before offering Recall only or Recall and form new memories.

### Simulator acceptance

Run `swift test` for the Swift SDK contract and `python3 scripts/test-sdk-operation-scope.py` for the generated API boundary. The optional live tests require a **disposable** GAIA deployment. They edit a journal and make billable provider calls.

The native `SelfHostedSignInTests/testLocalBrowserRoundTrip` also exercises production OAuth server discovery and restoration on a disposable preview. The optional identity correction requires `GAIA_QA_IDENTITY_SEARCH`, `GAIA_QA_IDENTITY_ENTRY_ID`, and `GAIA_QA_IDENTITY_CORRECTION`. Use a disposable record. Set `GAIA_QA_APPROVED_ORIGIN` to the exact expected HTTPS website before supplying preview credentials. The read-only `testSignedInIdentityPreviews` checks the configured server on an already signed-in installation, opens the identity screens and cancels both deletion previews. Set its search term to match the current wording. The runner retains screenshots as XCTest attachments.

To exercise consent withdrawal after a deployment is disabled, set `GAIA_IDENTITY_DISABLED_UI_PORT` to a disposable loopback fixture with previously active consent and run `GaiaUITests/testWithdrawAdaptiveIdentityConsentWhileUnavailable`. The test turns identity off, relaunches the app and verifies that the change persisted.

For a repeatable native transport check, run `node scripts/identity-acceptance-relay.mjs` on the backend host. It accepts only the configured loopback backend, enumerated identity and project operations, and the two configured voice chats. Run `node --test scripts/test-identity-relay-routes.mjs` to check this boundary. Set the following environment variables first.

| Variable | Fixture value |
| --- | --- |
| `GAIA_FRAMEWORK_CHECKOUT` | Framework checkout with its Node dependencies installed |
| `GAIA_IDENTITY_FIXTURE_API` | Local API root, for example `http://127.0.0.1:3001/api/v1` |
| `GAIA_IDENTITY_FIXTURE_TOKEN_FILE` | Private file containing the disposable account’s access token, or fixture JSON with a `token` field |
| `GAIA_IDENTITY_FIXTURE_ASSISTANT` | Disposable named Assistant ID, in **Recall and form new memories** mode |
| `GAIA_IDENTITY_REGULAR_CHAT`, `GAIA_IDENTITY_FRESH_CHAT` | Two distinct chats of that Assistant, one regular and one Fresh |
| `GAIA_IDENTITY_VOICE_PCM` | A synthetic 24 kHz mono PCM16LE speech clip under 30 seconds, discussing a shared experience |
| `GAIA_IDENTITY_RELAY_PORT` | Optional fixed loopback port. The relay otherwise prints its allocated port. |
| `GAIA_IDENTITY_TIGHTEN_PROJECT` | Optional disposable Default project. The SDK test converts it to project-only and verifies the new revision. |

Enable conversation learning, identity reflection and both voice runtimes on the backend. Seed the named journal with a disposable entry mentioning “pauses” for the journal editing test. Keep the relay on loopback. Forward that port over SSH when the Simulator and backend are on different machines.

Set `GAIA_IDENTITY_VOICE_PORT` to the relay’s port in the Xcode test environment for `LiveVoiceTests/testAdaptiveIdentityVoiceInRegularAndFreshChats` and `RealtimeSocketLifecycleTests/testAdaptiveIdentityWithRealtimeGateway`. Set `GAIA_IDENTITY_UI_PORT` and optionally `GAIA_IDENTITY_UI_ASSISTANT` for `GaiaUITests/testAdaptiveIdentityJournalOnSimulator`. The voice tests send synthetic audio through GAIA’s managed WebSocket and realtime gateway respectively. They require a caller transcript and a reply. After reflection, verify that the regular journal has grounded entries for its conversation ID and the Fresh chat has none. A Simulator run does not exercise a physical microphone or speaker.

To verify explicit sharing, supply `GAIA_IDENTITY_UI_LESSON` with distinctive wording from an active named Assistant lesson and run `GaiaUITests/testShareNamedIdentityLessonWithGAIA`. It confirms the share in the Assistant’s journal and checks the copy in GAIA’s journal. The voice tests poll the journal for new regular-chat reflections and verify that Fresh produced no entries.

## Versions and publishing

| What ships | Authoritative version | How it is distributed |
| --- | --- | --- |
| Overall GAIA Apple release | GitVersion on the release or hotfix merge | GitHub Release tagged `apple-vX.Y.Z`, with the app/build and SDK versions in its notes |
| Apple app and widget | `Gaia/Configs/AppVersion.xcconfig` (`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`) | Xcode archive and normal Apple distribution |
| GaiaSDK | `SDK_VERSION` | Plain Git SemVer tag, such as `0.8.0` or `0.8.0-rc.7`, resolved by Swift Package Manager |

Use a same-repository `release/X.Y.Z` or `hotfix/X.Y.Z` branch for an overall release. Use a **merge commit** into main so the workflow can verify the reviewed branch. Release branch pushes create an SDK release candidate when the package changes. The merge creates the overall GitHub Release and claims the stable SDK tag if due. A UI-only release can reuse the current SDK version. Edit the one-line `SDK_VERSION` file at the repository root. The manifest’s `swift-tools-version` selects the Swift toolchain, while the Git tag selects the version consumers install. Bump `SDK_VERSION` when package sources or the manifest change after a stable SDK tag. Feature PRs do not create releases. No workflow uploads the app to Apple.

SwiftPM reads the manifest from the tagged Git revision. Publish the SDK tag in the repository consumers use as their package URL. Reserve plain and v-prefixed SemVer tags for the SDK. Use the `apple-v` prefix for overall releases.

See [Apple’s package publishing guide](https://developer.apple.com/documentation/xcode/publishing-a-swift-package-with-xcode) and [Swift Package Index submissions](https://swiftpackageindex.com/add-a-package).
