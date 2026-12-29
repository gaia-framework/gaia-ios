import SwiftUI

/// The workspace supplies playback. A saved recording and synthesized speech
/// use the same compact controls, with different labels and data sources.
public struct CodeResponseActions: View {
    private let text: String
    private let reader: CodeAnswerReader?
    private let isTranscript: Bool
    private let addToDraft: ((String) -> Void)?

    init(answer: String, reader: CodeAnswerReader?) {
        self.text = answer
        self.reader = reader
        self.isTranscript = false
        self.addToDraft = nil
    }

    public init(transcript: String, recording: CodeAnswerReader?, addToDraft: ((String) -> Void)?) {
        self.text = transcript
        self.reader = recording
        self.isTranscript = true
        self.addToDraft = addToDraft
    }

    public var body: some View {
        HStack(spacing: 4) {
            CodeCopyButton(text: text, title: isTranscript ? "Copy transcript" : "Copy response")
            if let reader {
                let title = playbackTitle(playing: reader.reading)
                Button(action: reader.toggle) {
                    Image(systemName: reader.reading ? "stop.fill" : "speaker.wave.2")
                        .frame(width: activityHitHeight, height: activityHitHeight)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(reader.reading ? Color.accentColor : .secondary)
                .accessibilityLabel(Text(title))
                .accessibilityIdentifier(isTranscript ? "voice.replay" : "code.answer.read")
                .help(Text(title))
            }
            if let addToDraft {
                Button {
                    addToDraft(text)
                } label: {
                    Image(systemName: "text.badge.plus")
                        .frame(width: activityHitHeight, height: activityHitHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Add transcript to draft")
                .accessibilityIdentifier("voice.insert")
                .help("Add transcript to draft")
            }
        }
        .font(.callout)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .textSelection(.disabled)
    }

    private func playbackTitle(playing: Bool) -> String {
        if isTranscript {
            return playing ? "Stop playing original voice recording" : "Play original voice recording"
        }
        return playing ? "Stop reading" : "Read aloud"
    }
}
