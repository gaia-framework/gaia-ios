# Native speech tools

For continuous conversations through GAIA, see [Live voice](live-voice.md).

Create → Speech opens three focused SwiftUI destinations:

- **Create Speech:** message, chosen voice, delivery summary, Generate Speech, and Recent Clips.
  The full catalog lives in a searchable sheet with provider/language filters and pinned voices.
  Delivery presets and custom instructions have a separate form. Generated audio retains local
  history, rename, playback, seeking, share, and delete actions. Clip references resolve inside the
  current app container, including legacy absolute paths, so installation/restore container changes
  do not invalidate saved clips. Bulk deletion asks for confirmation.
- **Transcribe:** File / Live segmented control. Model choices and optional settings come from
  the configured backend's capabilities, rather than a hard-coded provider list.
- **Translate:** choose a target language, speak into the microphone, and read the original and translated text. The screen also offers audio export and connection diagnostics.

Use Transcribe to preserve the spoken language and Translate for live speech in another language.

## Transcription contracts

`SpeechService.transcription` shares the application's APIClient configuration and current
keychain authentication. No provider credential belongs in the native client.

- GET `/audio/speech/stt/capabilities`
- POST `/audio/speech/stt/recognize`: multipart file, model/provider, optional context;
  JSON result or SSE when `stream=true` and `file-stream` is advertised.
- WebSocket `/realtime/transcriptions`: configure, binary mono PCM16LE at 24 kHz,
  commit, stop/finalize; cancellation closes the socket. Capture has its own audio engine.

File input supports Files import and a voice note of up to 60 seconds. Imports are copied from
security-scoped URLs into temporary app storage. File format/size and applicable context limits
are validated. Optional language hints, keywords, prompts, smart/verbatim, speaker labels, and
word or turn timestamp options follow model capabilities. Expand **Word timings** for start and end times in seconds when the result includes them. Expand **Turn timings** when the model returns timed segments. Speaker labels and detected languages appear when available.

Live input supports the microphone and incremental AVAudioFile replay at real-time pace,
without speaker playback. The client waits for configured acknowledgement before starting
capture, bounds queued microphone audio, respects frame/session limits, and supplies manual
phrase completion only when appropriate. Stop finalizes, Cancel aborts, and leaving/backgrounding
stops capture. Stale tasks cannot replace current state. Finalized turns retain ordering and cannot
be overwritten by later partials. In-progress text remains separately available after interruptions.
Stop ends microphone capture, drains its bounded audio queue and pending phrase command, then sends
one stop command. A server stopped event seals the session against late send errors; a disconnect
without that acknowledgement remains an interruption. Replay stops at the current chunk when the
user finalizes early, rather than sending the remainder of the file.
Microphone buffers are coalesced into approximately 100 ms PCM messages;
the last shorter message is flushed on stop. This avoids unnecessary per-message backend work.
Connection failures retain error domain/code, close code and lifecycle state in collapsed diagnostics.

Transcripts are temporary. Copy or share TXT/JSON before leaving. JSON preserves word annotations
or live item/finalization metadata. This workflow does not create chat turns or assistant responses.
