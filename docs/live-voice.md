# Live voice

On a compatible server, select **Agent Teams** in the call or conversation settings
to coordinate specialist work. Live advertises team support only after confirming
the server capability and saved opt-in. An existing conversation uses its own
setting or inherits its Assistant’s choice. Open **Call details → Activity**
and choose a team to review its plan, workers and peer messages. Open the
worker for any tool approval. Accepting its result is a separate decision.
Saved calls and chats retain their plans after the call ends.

For **Muse Realtime Voice** on a compatible server, select Meta in a conversation
or the voice call screen. Search large catalogs by name, language or tone.
Muse uses audio without camera sharing. Models with two delegation modes offer
**Tool handling**. Choose **Use default** to inherit the assistant or server
setting, **GAIA (client)** or **Provider (Responses)**. Reconnecting keeps the
original call's choice. Changing models resets it.

Muse shows live captions for both speakers. Words can change as the call
continues. Only confirmed transcript entries are saved or used for spoken
decisions. Unfinished previews disappear when the call disconnects.

A voice call can start in the Voice tab or within an existing chat. Both use the same [voice session manager](../Gaia/ViewModels/Realtime/VoiceSessionManager.swift). A standalone call creates a conversation for its messages. The selected voice model is independent of the conversation’s reasoning model.

## Earlier conversations

When a saved call reply or delegated task includes an [earlier discussion](swift-sdk.md#pinning-chats-and-reading-earlier-messages), tap the source to open a read-only sheet. Choose **Back to answer** to return to the call. If GAIA asks which conversation you mean, say the title or describe the decision. Choosing a source leaves any pending approvals in place. Fresh calls do not offer earlier-chat sources.

## Live captions and camera

**GPT-Live 1.2** supports camera sharing with **GAIA (client)** and **Provider (Responses)** tool handling. With Provider (Responses), the provider may also pass selected camera frames to the reasoning model. **GPT-Live 1.1** has no camera option. The app checks the model catalog and the connected session before allowing frames, including after a reconnect.

For new OpenAI calls without a saved preference, the app uses the server’s Live default, normally **GPT-Live 1.2**. **GPT-Live 1.1** remains selectable when offered. Existing Live and Realtime choices take priority. This leaves Azure and other providers’ defaults unchanged.

Choose a model and voice before the call, or save a default under **Settings → Realtime Voice → Call model**. Selecting **Realtime provider default** uses the previous provider and voice. The server controls availability. An unavailable Live default requires a new choice.

Gemini Live 1 accepts speech and typed context. To ask a question about a saved image, choose a task model with image input and open **Call details → Send text or images**. Gemini Live Duplex 1 supports speaking and listening simultaneously. Give it instructions aloud. Both show the caller and assistant captions separately. **Call details** shows the full transcript, delegated tasks and approvals.

When the server advertises camera sharing, choose **Share camera** during an active call. Choose the front or back camera when both are available and confirm camera access. The full-screen preview runs locally. Where supported, the frame rate menu lets you choose 30 or 60 fps for capture and preview. You can switch cameras, mute the microphone, end the call, or choose **Stop sharing** to continue by voice. If camera access is denied, choose **Open Settings** to change it or **Dismiss** to continue without video. Muting the microphone leaves camera sharing unchanged.

**GPT-Live 1.2** streams H.264 when the catalog and connected session both advertise `continuousVideo` and a valid `videoStreamFps` (1–60). The lower advertised limit, camera speed and connection determine delivery. Without streaming support, sharing stays off. There is no JPEG fallback for OpenAI. **Gemini Live** models that use still frames receive up to one JPEG per second.

Each call starts with the camera off. Closing the preview, leaving the app, reconnecting or ending the call stops sharing. Restart it explicitly if needed. The app sends the visible camera crop, skips frames under load and does not add them to the Media Library. Avoid sharing sensitive scenes. Descriptions of what the model sees may appear in the transcript.

If a task needs approval or other input during camera sharing, choose **Stop sharing to review**. The voice call stays connected while Activity opens. You can restart sharing after reviewing the task.

## Activity in a regular call

Ask “What changed since my last check?” or “How’s the launch checklist from yesterday’s chat going?” When choosing tools manually, select `get_briefing` for the latest updates and `find_work` for a specific assignment in the same destination. If several items match, name the one you mean. Fresh calls and chats exclude personal Activity tools.

Use `plan_next_steps` or `use_routine` to preview a plan. A spoken preview leaves the current Activity draft intact. If the server offers `propose_routine`, you can ask GAIA to save a proposal from the reviewed version and defaults. The proposal requires approval. Open [Activity](swift-sdk.md#briefings-and-planning-across-assignments) to check the actual targets, start the assignment and approve changes separately. Ending the call leaves accepted work in Activity. Check its status before repeating a request after a disconnect.

For proactive assignment offers, choose decisions or completions under **Assignment alerts & learning**. In Insights, enable **Offer updates during voice calls** and switch on **Spoken briefings** under **Goals, situations & learning**. Offers require an eligible personal call and a private audio route. GAIA waits for consent before speaking details. Project or named-assistant updates stay out of the call.

## Reviewing Desk proposals

In a personal chat or a call that supports the selected tools, ask GAIA to draft a message, revise a recipient, add a saved attachment or save a draft instead of sending. `list_integrations` and `find_desk_items` locate accounts and sources. `prepare_desk_mail` prepares or revises a mail review. `prepare_desk_action` supports summaries and changes such as mail organization. The original `prepare_desk_item` tool remains available for private proposals.

Choose **Review in Desk** from chat or call details, or open **Activity → Desk** after the call. Check the exact current content, recipients, attachments and account. A spoken yes, a general tool approval or reconnecting does not approve a Desk change. Revisions need a new review. An active call stays in place when you open Desk. If a call mode lacks a needed tool, open **Mail → Ask GAIA** to continue in a new regular chat.

Use `track_mail_reply` or `schedule_mail_briefing` to propose a mailbox check. `list_mail_tracking` lists existing checks and `cancel_mail_tracking` proposes stopping one. Review the schedule or message and confirm on screen. A cancellation must match a current check on the signed-in account. Use **Manage mail checks** to return to the Mail section.

See [Desk in GaiaSDK](swift-sdk.md#desk) for the review and recovery contract.

## Transport and audio

The [voice service](../Gaia/Services/Voice/VoiceService.swift) reads the selected server’s authenticated model catalog. Both runtimes connect to GAIA. The iOS app does not open a WebRTC session directly with a model provider.

| Runtime | Model selection | Audio path |
| --- | --- | --- |
| Realtime, protocol 0 | For `azure:gpt-realtime-2.1`, the app requests `/realtime` with `platform=azure` and the conversation ID. It sends the catalog’s `providerModel` in the session configuration. | GAIA WebSocket |
| Live, protocol 1 | The app sends the full catalog ID, such as `azure:gpt-live-1.1`, over `/live`. That socket carries call controls throughout the session. | GAIA WebSocket or [LiveKit WebRTC](../Gaia/Services/Voice/LiveKitVoiceAudio.swift) when GAIA issues a short-lived media grant |

The picker prefers Realtime when both runtimes are available. A Live-only server can select a configured Live model with a usable voice. If the catalog fails to load or has no available models, **Check again** refreshes the list without starting a call. If a selected model disappears or becomes unavailable on refresh, choose another model before starting a call. Managed Live requires mono `pcm16le` at 24 kHz. The deployment owns provider credentials and any mapping to an Azure deployment name.

Microphone mute discards queued input. Speaker mute controls playback separately. When a session reconnects, restore GAIA’s saved conversation context and discard microphone packets from the previous connection. End Call releases local audio. A Run already accepted by the backend can continue after the call ends.

### Checking LiveKit in the simulator

Use a disposable owner with a test assignment, a reachable LiveKit room and WebSocket audio fallback disabled. In a simulator-only test harness, enable LiveKit’s manual rendering mode before opening the room. Send synthetic speech through the SDK mixer and capture the admitted assistant track with an audio renderer. The manual mixer supplies its own frames. Switching its input availability during publication can interrupt the render thread, so the app leaves that graph running. Normal microphone calls still publish muted before accepting speech.

Check both directions of the RTC track statistics, listen to the returned samples and compare the saved transcript with the expected assignment. Repeat in Fresh and verify that no Activity tool ran and no private result was spoken. Drop the control connection, confirm the same session returns with a newer epoch and media generation, then verify a new spoken exchange and close the call. This exercises the network and codec paths. Test physical microphones, output routes and interruption handling separately on a device.

## History and recording

The call details show captions, task results, and tool approvals. Typed input remains a draft until acknowledged. Match an approval to its conversation and Run and refresh an uncertain decision before enabling another submission. For the corresponding chat behavior, see [Runs and tool approvals](tool-status.md).

Full-call recording is an explicit user choice when the deployment supports it. Recorded segments and assistant audio can become available after the call. Resolve saved media by its stable identity and fetch a fresh authorized URL for playback. For file transcription and speech generation, see [Speech tools](speech.md).
