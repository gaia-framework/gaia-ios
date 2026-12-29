import SwiftUI

struct AudioVisualizerView: View {
    var inputLevel: CGFloat
    var assistantLevel: CGFloat = 0
    var isAssistantSpeaking = false
    var isMuted = false
    var height: CGFloat = 240
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var silent: Bool { isMuted && !isAssistantSpeaking }
    private var level: CGFloat { silent ? 0 : min(max(isAssistantSpeaking ? assistantLevel : inputLevel, 0), 1) }
    private var tint: Color {
        if silent {
            .orange
        } else if isAssistantSpeaking { .indigo } else { .cyan }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion || silent)) { context in
            let phase = reduceMotion || silent ? 0 : context.date.timeIntervalSinceReferenceDate
            GeometryReader { geometry in
                let diameter = min(140, geometry.size.height * 0.56)
                VStack(spacing: 24) {
                    ZStack {
                        Circle().fill(tint.opacity(0.08))
                        Circle().stroke(tint.opacity(0.16), lineWidth: 1).padding(12)
                        let audioSymbol: String = if silent {
                            "mic.slash.fill"
                        } else if isAssistantSpeaking {
                            "speaker.wave.2.fill"
                        } else {
                            "waveform"
                        }
                        Image(systemName: audioSymbol)
                            .font(.system(size: diameter * 0.28, weight: .medium)).foregroundStyle(tint)
                    }.frame(width: diameter, height: diameter)
                    HStack(alignment: .center, spacing: 5) {
                        ForEach(0..<24, id: \.self) { index in
                            let wave = abs(sin(phase * 4 + Double(index) * 0.6))
                            let barHeight: CGFloat = if silent {
                                4
                            } else if reduceMotion {
                                12
                            } else {
                                5 + level * 48 * CGFloat(wave)
                            }
                            Capsule().fill(tint.opacity(silent ? 0.35 : 0.85))
                                .frame(width: 4, height: barHeight)
                        }
                    }.frame(height: 52)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
