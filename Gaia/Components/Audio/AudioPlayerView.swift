import SwiftUI
import AVFoundation

struct AudioPlayerView: View {
    @ObservedObject var audioService: AudioService
    @Binding var isPlaying: Bool

    var body: some View {
        if audioService.audioPlayer != nil && (audioService.isPlaying || audioService.isPaused) {
            VStack(spacing: 10) {
                HStack {
                    Button(action: {
                        if audioService.isPlaying {
                            audioService.pauseAudio()
                        } else if audioService.isPaused {
                            audioService.resumeAudio()
                        } else {
                            // Handle the case where audio is neither playing nor paused
                            if let data = audioService.audioPlayer?.data {
                                audioService.playAudio(from: data)
                            }
                        }
                    }) {
                        Image(systemName: audioService.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 32))
                            .foregroundColor(.blue)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel(audioService.isPlaying ? "Pause audio" : "Play audio")

                    Slider(value: $audioService.currentTime, in: 0...audioService.duration, onEditingChanged: { editing in
                        if !editing {
                            audioService.seek(to: audioService.currentTime)
                        }
                    })
                    .tint(.accentColor)
                    .accessibilityLabel("Playback position")

                    Button(action: {
                        audioService.stopAudio()
                        isPlaying = false
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Stop audio")
                }
                .padding(.horizontal)

                HStack {
                    Text(audioService.currentTimeString)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(audioService.formatTime(audioService.duration))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
            }
            .padding()
            .background(.regularMaterial)
            .cornerRadius(12)
            .shadow(radius: 5)
            .padding(.horizontal)
            .padding(.top, 10) // Ensure there is some top padding to separate from the top of the screen
            .transition(.move(edge: .top))
            .animation(.easeInOut, value: isPlaying)
        }
    }
}

struct BlurView: UIViewRepresentable {
    var style: UIBlurEffect.Style
    
    func makeUIView(context _: Context) -> UIVisualEffectView {
        return UIVisualEffectView(effect: UIBlurEffect(style: style))
    }
    
    func updateUIView(_: UIVisualEffectView, context _: Context) { /* Configuration is fixed for this presentation. */ }
}
