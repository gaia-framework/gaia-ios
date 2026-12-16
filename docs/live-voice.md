# Live voice

A voice call can start in the Voice tab or within an existing chat. Both use the same [voice session manager](../Gaia/ViewModels/Realtime/VoiceSessionManager.swift). A standalone call creates a conversation for its messages. The selected voice model is independent of the conversation’s reasoning model.

## Activity in a regular call

When available, ask “What changed since my last check?” or “What should I do next?” You can also ask to preview a saved routine. With a custom tool selection, enable `get_briefing`, `plan_next_steps` and `use_routine` as needed. These tools are excluded from Fresh calls and chats. A spoken preview leaves the current Activity draft intact. Open [Activity](swift-sdk.md#briefings-and-planning-across-assignments) to review the steps, start the assignment or approve a change.

For proactive assignment offers, choose decisions or completions under **Assignment alerts & learning**. In Insights, enable **Offer updates during voice calls** and switch on **Spoken briefings** under **Goals, situations & learning**. Offers require an eligible personal call and a private audio route. GAIA waits for consent before speaking details. Project or named-assistant updates stay out of the call.

## Transport and audio

The [voice service](../Gaia/Services/Voice/VoiceService.swift) reads the selected server’s authenticated model catalog. Use the advertised runtime and transports when connecting. The GAIA WebSocket carries Live control messages. Audio travels over that socket or through [LiveKit audio](../Gaia/Services/Voice/LiveKitVoiceAudio.swift), depending on the route. The server supplies short-lived grants for the session.

Microphone mute discards queued input. Speaker mute controls playback separately. When a session reconnects, restore GAIA’s saved conversation context and discard microphone packets from the previous connection. End Call releases local audio. A Run already accepted by the backend can continue after the call ends.

## History and recording

The call details show captions, task results, and tool approvals. Typed input remains a draft until acknowledged. Match an approval to its conversation and Run and refresh an uncertain decision before enabling another submission. For the corresponding chat behavior, see [Runs and tool approvals](tool-status.md).

Full-call recording is an explicit user choice when the deployment supports it. Recorded segments and assistant audio can become available after the call. Resolve saved media by its stable identity and fetch a fresh authorized URL for playback. For file transcription and speech generation, see [Speech tools](speech.md).
