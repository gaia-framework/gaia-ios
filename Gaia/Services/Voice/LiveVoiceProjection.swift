import GaiaSDK
import Foundation

enum LiveVoiceProjection {
    /// Only a newly applied caption may advance a pending spoken decision.
    @discardableResult
    static func apply(_ event: LiveVoiceEnvelope, to state: inout LiveVoiceState) throws -> VoiceCaption? {
        switch event.type {
        case "conversation.entry.added", "conversation.entry.updated":
            struct Payload: Decodable { let entry: VoiceCaption }
            let caption = try event.decodePayload(Payload.self).entry
            guard caption.sessionId == state.sessionId, caption.sessionId == event.sessionId,
                  caption.epoch == event.epoch, state.epoch == 0 || caption.epoch == state.epoch,
                  state.generation == 0 || event.generation == state.generation,
                  !caption.id.isEmpty, !caption.messageId.isEmpty else { return nil }
            let previous = state.captions.last { $0.id == caption.id }
            if let previous, previous.messageId != caption.messageId || previous.speaker != caption.speaker ||
                previous.index != caption.index || previous.epoch != caption.epoch { return nil }
            guard caption.revision > (previous?.revision ?? -1) else { return nil }
            state.captions = VoiceCaption.merge(state.captions, [caption])
            return caption
        case "voice.caption.preview":
            applyPreview(event, to: &state)
        case "message.persisted":
            applyTypedMessage(event, to: &state)
        case "voice.recording.updated":
            state.recordingActive = state.connection == .active && (event.payload["fullCallActive"]?.boolValue ?? state.recordingActive)
            state.recordingStatus = event.payload["status"]?.stringValue ?? state.recordingStatus
            // Later segment/off updates must not hide an earlier loss of saved audio.
            if state.recordingStatus == "failed" {
                state.recordingWarning = "Audio could not be saved. Check any available recordings."
            } else if state.recordingStatus == "partial" && state.recordingWarning == nil {
                state.recordingWarning = "Some audio could not be saved. Check recordings for gaps."
            }
        case "voice.task.event", "voice.task.associated", "voice.task.result":
            if let runId = event.payload["runId"]?.stringValue, !state.taskRunIds.contains(runId) { state.taskRunIds.append(runId) }
        case "voice.session.usage":
            state.usageSeconds = event.payload["seconds"]?.voiceNumber
            state.usageComplete = event.payload["complete"]?.boolValue == true
        default: break
        }
        return nil
    }

    private static func applyPreview(_ event: LiveVoiceEnvelope, to state: inout LiveVoiceState) {
        guard state.connection == .active, let sessionId = state.sessionId, event.sessionId == sessionId,
              event.conversationId == nil || event.conversationId == state.conversationId,
              event.epoch == state.epoch, event.generation == state.generation,
              let id = event.payload["id"]?.stringValue, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let speaker = event.payload["speaker"]?.stringValue, speaker == "user" || speaker == "assistant",
              let text = event.payload["text"]?.stringValue else { return }

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state.captionPreviews.removeAll { $0.id == id && $0.speaker == speaker }
        } else {
            let preview = VoiceCaptionPreview(id: id, speaker: speaker, text: text)
            if let index = state.captionPreviews.firstIndex(where: { $0.speaker == speaker }) {
                state.captionPreviews[index] = preview
            } else {
                state.captionPreviews.append(preview)
            }
        }
    }

    private static func applyTypedMessage(_ event: LiveVoiceEnvelope, to state: inout LiveVoiceState) {
        guard let sessionId = state.sessionId, let conversationId = state.conversationId,
              event.sessionId == sessionId, event.conversationId == conversationId,
              event.epoch == state.epoch, event.generation == state.generation,
              event.payload["role"]?.stringValue == "user", event.payload["provenance"]?.stringValue == "typed",
              let messageId = event.payload["messageId"]?.stringValue, !messageId.isEmpty,
              let content = event.payload["content"]?.arrayValue else { return }
        let items = content.compactMap(\.objectValue)
        let text = items.filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var imageMediaIds: [String] = []
        for item in items where item["type"]?.stringValue == "image" {
            if let id = item["mediaId"]?.stringValue, !id.isEmpty, !imageMediaIds.contains(id) { imageMediaIds.append(id) }
        }
        guard !text.isEmpty || !imageMediaIds.isEmpty else { return }
        let existing = state.typedInputs.firstIndex { $0.messageId == messageId }
        let anchor = existing.map { state.typedInputs[$0].afterCaptionId } ?? state.captions.last?.id
        let input = VoiceTypedInput(messageId: messageId, text: text, imageMediaIds: imageMediaIds, afterCaptionId: anchor)
        if let existing { state.typedInputs[existing] = input } else { state.typedInputs.append(input) }
    }

    static func readyRecording(allowed: Bool, active: Bool, to state: inout LiveVoiceState) {
        state.recordingAllowed = allowed
        state.recordingActive = active
        if active && state.recordingStatus == "off" { state.recordingStatus = "active" }
    }

    static func restore(_ snapshot: VoiceSessionSnapshot, recordings: [VoiceRecording], to state: inout LiveVoiceState) {
        guard snapshot.session.sessionId == state.sessionId,
              state.conversationId == nil || snapshot.session.conversationId == state.conversationId else { return }
        state.captions = VoiceCaption.merge(state.captions, snapshot.entries.filter { $0.sessionId == state.sessionId })
        state.recordings = recordings
        state.usageSeconds = snapshot.session.usageSeconds
        state.usageComplete = snapshot.session.usageComplete
        for task in snapshot.tasks where !state.taskRunIds.contains(task.runId) { state.taskRunIds.append(task.runId) }
    }
}

extension JSONValue {
    var voiceNumber: Double? {
        guard case .number(let number) = self, number.isFinite else { return nil }
        return number
    }
}
