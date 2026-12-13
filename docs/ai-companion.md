# AI Companion on iPhone, iPad and Mac

Open **Settings → AI Companion** to preview the character. The built-in preview loops locally, without starting a call or sending data to GAIA. On an Apple silicon Mac, the same SwiftUI app runs as **Designed for iPad**.

| Setting | Behavior |
| --- | --- |
| AI Companion | Hides every companion surface and stops reaction requests when switched off. Saved choices remain on this device for this account and server. |
| Motion style | Calm, Balanced or Lively. Balanced is the default. |
| Always show a still image | Skips WebGL and AI direction. The system Reduce Motion setting also selects this behavior. |
| Show in new voice calls | Off by default. Use the sparkles control during a call to change the current call only. |
| Text chats | Off by default. Activity displays local progress. Expressive allows GAIA to direct reactions for newly submitted messages. |
| Background tasks | Off by default. Key updates surfaces approvals, other attention requests and outcomes. All activity also shows ongoing work when navigating away from a chat. |
| Personalize AI reactions | Off by default. Allows the server to apply available identity and memory context according to its existing policies. |

## Call and chat behavior

In an inline call, expand the panel to reach the companion toggle. In a full call, use the sparkles in the navigation bar. An active Live call with the companion visible can follow you to another page inside GAIA. The compact bar includes elapsed time, mute, speaker and hang-up controls. Tap the call to return to full controls. Hiding the companion during a minimized call leaves the audio controls available. The older Realtime transport supports audio-driven motion only. Its approval handlers stay with the original call view and its normal disconnect behavior is unchanged.

In chat, the companion can replace in-progress status for an active answer. Approval controls and tool details stay native. The dismisser restores ordinary progress for that reply. After success, the character settles and hands the row back to normal run history. The background bar follows up to six recent conversations while the app is active, with priority given to voice calls. Tapping a task returns to its chat. Closing the bar removes that item from tracking and leaves the task running.

## Renderer and requests

The application target copies the entire `Gaia/CompanionRenderer` folder. The HTML contains the renderer and GLB. The WebKit view accepts only its packaged page, uses a nonpersistent data store and has no native message bridge. Its inputs are presentation values such as phase, level, style and validated pose labels. Authentication, call audio, captions and approval actions stay outside WebKit. The still image is available during startup and when rendering fails.

The server must implement the companion routes for AI direction. The Apple app uses the configured server and its existing authenticated Swift client.

- `POST /voice/sessions/{sessionId}/companion-direction` receives a Live activity or up to four final caption lines, each limited to 480 UTF-16 units. Typed input in an active Live call can supply a user line. No microphone recording or image is sent in a direction request.
- `POST /runs/{runId}/companion/decisions` requests a reaction for a new Expressive chat turn or activity. The server resolves the text. Expressive must be available when you press Send. Enabling it later, switching off still mode or changing personalization during upload cannot authorize that earlier message. The client keeps a bounded record of sent cues to avoid repeat charges when the view remounts.
- The optional background bar checks existing run metadata approximately every five seconds while the app is active. It follows work already paused for budget or recovery when you leave the chat. A transient error hides the stale status while the app retries up to three times. Loss of access or a mismatched run, conversation or known account removes the item immediately. The bar never grants approval.
- The server controls model configuration and cost. Missing, late or invalid decisions leave ordinary activity motion in place. Audio, approvals and text delivery do not wait for a reaction.

## Mac acceptance checklist

Use a separate simulator or test profile. In **Connect to a server**, enter the HTTPS **website** origin supplied by the operator. For a tunnel, this is the public address, without a local port or API suffix. Verify that the website and issuer advertise the same [Apple login and API discovery settings](self-hosted-server.md#configure-discovery). The discovered API must be reachable from the Mac. The sign-in page, discovery document, API and voice sockets all need to reach the same test deployment. An HTML browser warning or the app shell in place of discovery JSON means the tunnel needs attention before signing in.

Run the checks from the root of the local checkout. Use a compatible Xcode, an iOS 18.6 or newer simulator and the existing project signing configuration. No publication, deployment or production account is needed.

```sh
swift test --filter CompanionTests
swift test
python3 scripts/test-sdk-operation-scope.py
bash scripts/test-swift-sdk-consumer.sh
bash scripts/validate-connected-devices-macos.sh
```

The last script resolves the local project, chooses an installed iPhone simulator, builds Debug and Release, runs the default app tests and analyzes Debug. Check that `GaiaTests/CompanionIntegrationTests.swift` ran, including its bundle check. In Xcode, open `Gaia/Companion/CompanionSettings.swift` and start the **AI Companion** SwiftUI preview for an offline animation check. Then open the **gaia-ios** scheme on iPhone, iPad and **My Mac (Designed for iPad)** where available.

For an optional real call, sign in to a disposable QA deployment. Set `GAIA_LIVE_TEST_API_URL` to the exact selected HTTPS API URL and `GAIA_LIVE_COMPANION=1` in the test environment. Run only `LiveRunExecutionAcceptanceTests/testLiveCompanionOwnership`. This creates a chat, requests microphone permission and starts one billable Live session with microphone and output muted. It checks ownership during connection, minimizing, restoring, disabling the companion and hanging up. Remove the opt-in flag after testing.

For an offline check with Docker, run `node scripts/validate-live-voice.mjs`. The validator uses Swift 6.1.3 and exercises permission changes, paused work, temporary failures and Live ownership. The startup test uses simulated provider state and a substitute for Combine.

1. Check portrait and landscape, large Dynamic Type, VoiceOver, dark and light appearances. Confirm the canvas stays transparent and buttons have distinct labels. Record a short clip of the active preview and a still screenshot with Reduce Motion enabled.
2. Sign in to a disposable local QA account with the matching GAIA backend. Master off, verify normal voice controls, status, elapsed time and approvals, with zero renderer and direction requests. Verify account and server switches do not carry over preferences, call state or tasks.
3. Enable Activity. Send a slow request, test an approval, approve and reject separate requests, then dismiss another companion row. Verify there is one progress row, standard approval actions and ordinary history at completion. Check there are no direction requests.
4. Repeat with Expressive. Inspect only redacted request paths and counts. Reopen an older conversation and check no previous user turn is submitted again. Simulate a slow or unavailable direction endpoint and verify streaming continues.
5. Try both background modes, leave a running chat, return through the task bar, hide a task, and change tabs with two pending conversations. Confirm a waiting approval remains actionable only in its own chat.
6. Make inline and full Live calls, toggle the character, interrupt speech and test muted input, muted output, headphones, speaker, call recovery and a delegated task. Navigate away and return via the bar. Confirm one session, no duplicate microphone, no duplicate audio and a working end button. Repeat with a legacy Realtime model to check its original lifecycle.
7. With each of master off, still mode and system Reduce Motion, verify no direction requests are sent. Background and foreground the app, sign out during active work and check that stale tasks and reactions disappear. Use Instruments to check memory, GPU and audio behavior through repeated calls and a long conversation.
8. Keep a Live call and a separate Realtime call open through at least one short-lived credential renewal each. Confirm the socket remains connected, the session stays the same and audio works before and after renewal. Do this with the companion on and off. Record renewal counts only, keeping bearer tokens, proofs and account data out of reports.
9. Exercise WebSocket audio separately from LiveKit media. On the WebSocket path only, a full 24 kHz playback buffer can wait up to 100 ms for device progress. A persistent stall still triggers bounded recovery. Verify mute, interruption and hang-up clear pending sound immediately, including when rapidly unmuting. Confirm old speech never leaks into a new connection.
10. With a minimized call in a disposable chat, delete an unrelated chat from a second client and verify the call stays active. Then delete the call's own conversation. On receiving the deletion event, the microphone and call should stop and the corresponding background task should disappear.
11. Enable chat activity and end an inline Realtime call. Leave the panel open and send a message. Check that the normal chat companion returns. Also verify that a reconnect keeps the call in control and that a permanent connection failure releases it.

Swift source parsing, Linux fixture tests and a standalone WebKit preview do not validate Apple code signing, app resource loading, SwiftUI layout, WKWebView GPU support, audio routes or real calls. Run the native checks above before release. Keep the screenshots, clips and redacted test results local.
