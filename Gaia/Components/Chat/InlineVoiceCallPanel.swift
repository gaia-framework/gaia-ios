import GaiaSDK
import SwiftUI

struct InlineVoiceCallPanel: View {
    struct State {
        let isExpanded: Bool
        let title: String
        let subtitle: String
        let errorMessage: String?
        let levelTitle: String
        let level: CGFloat
        let orbTint: Color
        let orbSecondaryTint: Color
        let orbIcon: String
        let isActive: Bool
        let isUserSpeaking: Bool
        let isAssistantSpeaking: Bool
        let isConnecting: Bool
        let isReconnecting: Bool
        let isMuted: Bool
        let hasError: Bool
        let callDuration: TimeInterval
        let isConnected: Bool
        let isPreparing: Bool
        let optionsSummary: String
        let reduceMotion: Bool
    }

    let state: State
    @ObservedObject var manager: VoiceSessionManager
    @ObservedObject var companion: CompanionCenter
    let onExpand: () -> Void
    let onCollapse: () -> Void
    let onClose: () -> Void
    let onToggleMute: () -> Void
    let onToggleConnection: () -> Void
    let onShowOptions: () -> Void

    @GestureState private var dragOffset: CGFloat = 0
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var typeSize

    private var showsVideoControls: Bool {
        manager.usesLive && manager.model?.capabilities.continuousVideo != nil && manager.liveState.connection == .active
    }

    var body: some View {
        Group {
            if state.isExpanded && showsVideoControls {
                expandedPanel.frame(maxWidth: verticalSize == .compact ? 760 : 560)
            } else if state.isExpanded {
                expandedPanel
            } else {
                collapsedPanel
            }
        }
        .offset(y: max(0, dragOffset))
        .gesture(dragGesture)
        .animation(.snappy(duration: 0.24, extraBounce: 0.08), value: state.isExpanded)
        .animation(.snappy(duration: 0.18, extraBounce: 0), value: state.isAssistantSpeaking)
        .animation(.snappy(duration: 0.18, extraBounce: 0), value: state.isMuted)
        .animation(.snappy(duration: 0.18, extraBounce: 0), value: state.hasError)
        .animation(.snappy(duration: 0.18, extraBounce: 0), value: state.isReconnecting)
    }

    private var collapsedPanel: some View {
        HStack(spacing: 6) {
            Button(action: onExpand) {
                HStack(spacing: 8) {
                    character(size: 42)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(state.title)
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Circle()
                                .fill(state.orbTint)
                                .frame(width: 6, height: 6)
                        }

                        Text(state.subtitle)
                            .font(.caption)
                            .foregroundStyle(Color.gaiaMutedText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    timeBadge(size: 14, includesIcon: false)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Expand voice call")
            .accessibilityValue(state.title + ", " + formattedCallTime(state.callDuration))

            iconButton(
                name: state.isMuted ? "Unmute microphone" : "Mute microphone",
                systemImage: state.isMuted ? "mic.slash.fill" : "mic.fill",
                tint: state.isMuted ? .orange : Color.gaiaAccentCyan,
                isDisabled: !state.isConnected,
                action: onToggleMute
            )

            iconButton(
                name: state.isConnected ? "End call" : "Start call",
                systemImage: state.isConnected ? "phone.down.fill" : "phone.fill",
                tint: state.isConnected ? .red : .green,
                isDisabled: state.isPreparing,
                action: onToggleConnection
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(panelBackground(cornerRadius: 28))
        .overlay(panelStroke(cornerRadius: 28))
        .shadow(color: state.orbTint.opacity(0.07), radius: 7, x: 0, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .buttonStyle(.plain)
    }

    private var expandedPanel: some View {
        let landscape = showsVideoControls && verticalSize == .compact
        let layout = landscape ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
        return layout {
            callSummary
            panelActions
        }
        .padding(14)
        .background(panelBackground(cornerRadius: 28))
        .overlay(panelStroke(cornerRadius: 28))
        .shadow(color: state.orbTint.opacity(0.07), radius: 8, x: 0, y: 2)
    }

    private var callSummary: some View {
        VStack(alignment: .leading, spacing: 14) {
            Capsule(style: .continuous)
                .fill(Color.gaiaMutedText.opacity(0.28))
                .frame(width: 42, height: 5)
                .frame(maxWidth: .infinity)
                .padding(.top, 1)

            HStack(alignment: .center, spacing: 14) {
                character(size: showsVideoControls && verticalSize == .compact ? 48 : 62)

                VStack(alignment: .leading, spacing: 6) {
                    Text(state.title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(state.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.gaiaMutedText)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        iconButton(
                            name: "Collapse voice call",
                            systemImage: "chevron.down",
                            tint: .secondary,
                            isDisabled: false,
                            action: onCollapse
                        )

                        if !state.isConnected {
                            iconButton(
                                name: "Close voice panel",
                                systemImage: "xmark",
                                tint: .secondary,
                                isDisabled: false,
                                action: onClose
                            )
                        } else if showsVideoControls && companion.prefs.enabled {
                            VoiceCompanionToggle(manager: manager, compact: true)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                    }

                    if showsVideoControls && verticalSize == .compact {
                        timeBadge(size: 14, includesIcon: false)
                    } else {
                        timeBadge(size: 18, includesIcon: true)
                    }
                }
            }

            if let errorMessage = state.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.red.opacity(0.1))
                    )
            }

            HStack(spacing: 10) {
                callLevelPill

                controlButton(
                    title: state.isMuted ? "Unmute" : "Mute",
                    systemImage: state.isMuted ? "mic.slash.fill" : "mic.fill",
                    tint: state.isMuted ? .orange : .primary,
                    background: controlSurfaceFill,
                    isDisabled: !state.isConnected,
                    action: onToggleMute
                )

                controlButton(
                    title: state.isConnected ? "End" : "Start",
                    systemImage: state.isConnected ? "phone.down.fill" : "phone.fill",
                    tint: .white,
                    background: state.isConnected ? VoiceDetailStyle.destructive : .green,
                    isDisabled: state.isPreparing,
                    action: onToggleConnection
                )
            }
        }
    }

    @ViewBuilder private var panelActions: some View {
        if showsVideoControls, let session = manager.liveSession {
            LiveCallVideo(camera: session.camera, manager: manager, compact: true)
        } else {
            if companion.prefs.enabled && state.isConnected {
                VoiceCompanionToggle(manager: manager)
            }
            optionsButton
        }
    }

    private var optionsButton: some View {
        Button(action: onShowOptions) {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(state.orbTint)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(state.orbTint.opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Voice Options")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)

                    Text(state.optionsSummary)
                        .font(.caption2)
                        .foregroundStyle(Color.gaiaMutedText)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.gaiaMutedText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(controlSurfaceFill)
            )
        }
        .buttonStyle(.plain)
    }

    private var levelPercent: String {
        let level = state.isMuted && !state.isAssistantSpeaking ? 0 : state.level
        return Double(min(max(level, 0), 1)).formatted(.percent.precision(.fractionLength(0)))
    }

    private var callLevelPill: some View {
        HStack(spacing: 8) {
            Image(systemName: state.orbIcon)
                .foregroundStyle(state.orbTint)
            if !typeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    Text("\(state.levelTitle) \(levelPercent)").fixedSize()
                    Text(levelPercent).fixedSize()
                }
                .monospacedDigit()
            }
        }
        .font(.caption.weight(.semibold))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(controlSurfaceFill)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.levelTitle)
        .accessibilityValue(levelPercent)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($dragOffset) { value, currentOffset, _ in
                currentOffset = state.isExpanded ? max(0, value.translation.height) : 0
            }
            .onEnded { value in
                if state.isExpanded, value.translation.height > 34 {
                    onCollapse()
                } else if !state.isExpanded, value.translation.height < -20 {
                    onExpand()
                }
            }
    }

    private var controlSurfaceFill: Color {
        Color(uiColor: .secondarySystemFill).opacity(0.72)
    }

    @ViewBuilder private func character(size: CGFloat) -> some View {
        if companion.prefs.enabled && manager.showsCompanion {
            VoiceCompanion(manager).frame(width: size, height: size * 1.12)
        } else {
            orb(size: size)
        }
    }

    private func orb(size: CGFloat) -> some View {
        VoiceCallOrbView(
            level: state.level,
            tint: state.orbTint,
            secondaryTint: state.orbSecondaryTint,
            icon: state.orbIcon,
            isActive: state.isActive,
            isUserSpeaking: state.isUserSpeaking,
            isAssistantSpeaking: state.isAssistantSpeaking,
            isConnecting: state.isConnecting,
            isReconnecting: state.isReconnecting,
            isMuted: state.isMuted,
            hasError: state.hasError,
            reduceMotion: state.reduceMotion,
            size: size
        )
    }

    private func panelBackground(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.gaiaSurfacePrimary.opacity(0.46))
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private func panelStroke(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(Color(uiColor: .separator).opacity(0.3), lineWidth: 1)
    }

    private func iconButton(
        name: String,
        systemImage: String,
        tint: Color,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(isDisabled ? Color.gaiaMutedText : tint)
                .frame(width: 34, height: 34)
                .background(Circle().fill(controlSurfaceFill))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private func controlButton(
        title: String,
        systemImage: String,
        tint: Color,
        background: Color,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: systemImage).fixedSize()
                Label(title, systemImage: systemImage).labelStyle(.iconOnly)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .buttonStyle(.plain)
        .foregroundStyle(isDisabled ? Color.gaiaMutedText : tint)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isDisabled ? controlSurfaceFill : background)
        )
        .disabled(isDisabled)
    }

    private func timeBadge(size: CGFloat, includesIcon: Bool) -> some View {
        HStack(spacing: 7) {
            if includesIcon {
                Image(systemName: "timer")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(state.orbTint)
            }

            Text(formattedCallTime(state.callDuration))
                .font(.system(size: size, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, includesIcon ? 11 : 10)
        .padding(.vertical, includesIcon ? 8 : 7)
        .background(Capsule(style: .continuous).fill(controlSurfaceFill))
    }

    private func formattedCallTime(_ timeInterval: TimeInterval) -> String {
        let minutes = Int(timeInterval) / 60
        let seconds = Int(timeInterval) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

private struct VoiceCallOrbView: View {
    let level: CGFloat
    let tint: Color
    let secondaryTint: Color
    let icon: String
    let isActive: Bool
    let isUserSpeaking: Bool
    let isAssistantSpeaking: Bool
    let isConnecting: Bool
    let isReconnecting: Bool
    let isMuted: Bool
    let hasError: Bool
    let reduceMotion: Bool
    let size: CGFloat

    private var normalizedLevel: CGFloat {
        min(max(level, 0), 1)
    }

    private var iconSize: CGFloat {
        max(16, size * 0.28)
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate
            let wave = reduceMotion ? 0.45 : (sin(phase * 2.15) + 1) / 2
            let softWave = reduceMotion ? 0.35 : (sin(phase * 1.35 + 0.7) + 1) / 2
            let speechPulse = !reduceMotion && isUserSpeaking ? normalizedLevel * 0.16 : 0
            let assistantPulse = !reduceMotion && isAssistantSpeaking ? normalizedLevel * 0.11 : 0
            let connectingPulse = !reduceMotion && (isConnecting || isReconnecting) ? CGFloat(wave) * 0.055 : 0
            let errorPulse = !reduceMotion && hasError ? CGFloat(wave) * 0.045 : 0
            let pulse = 1 + speechPulse + assistantPulse + connectingPulse + errorPulse
            let userRingOpacityBase = reduceMotion ? 0.06 : 0.13
            let userRingLevelScale = normalizedLevel * (reduceMotion ? 0.06 : 0.18)
            let userRingWaveScale = CGFloat(wave) * (reduceMotion ? 0 : 0.04)
            let userRingLineWidth = max(1.2, size * 0.018)
            let outerStrokeOpacity = if hasError {
                0.42
            } else if isReconnecting { 0.34 } else { 0.18 }
            let outerStrokeWidth = max(2, size * 0.03)
            let outerScale = pulse + (reduceMotion ? 0.05 : 0.08)
            let ringAngle = Angle.degrees(reduceMotion ? 18 : phase * (isActive ? 42 : 22))
            let activeBarWidth = max(3, size * 0.04)
            let activeBarScale = reduceMotion
                ? 0.94
                : 0.78 + CGFloat(softWave) * 0.22 + normalizedLevel * (isUserSpeaking ? 0.5 : 0.3)

            ZStack {
                if isUserSpeaking && !isMuted && !hasError {
                    ForEach(0..<2, id: \.self) { index in
                        let ringOpacity = userRingOpacityBase - Double(index) * 0.04
                        let ringScale = 1.02 + userRingLevelScale + CGFloat(index) * 0.09 + userRingWaveScale

                        Circle()
                            .stroke(tint.opacity(ringOpacity), lineWidth: userRingLineWidth)
                            .scaleEffect(ringScale)
                    }
                }

                Circle()
                    .stroke(tint.opacity(outerStrokeOpacity), lineWidth: outerStrokeWidth)
                    .scaleEffect(outerScale)
                    .opacity(isMuted ? 0.3 : 0.82)

                Circle()
                    .stroke(
                        AngularGradient(
                            colors: [
                                tint.opacity(0.9),
                                secondaryTint.opacity(0.74),
                                tint.opacity(0.38),
                                tint.opacity(0.9)
                            ],
                            center: .center,
                            angle: ringAngle
                        ),
                        lineWidth: max(2.5, size * 0.04)
                    )
                    .scaleEffect(0.96 + speechPulse + assistantPulse)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.white.opacity(0.3),
                                tint.opacity(isMuted ? 0.2 : 0.56),
                                secondaryTint.opacity(isMuted ? 0.14 : 0.36)
                            ],
                            center: .topLeading,
                            startRadius: 2,
                            endRadius: size * 0.58
                        )
                    )
                    .overlay {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.24), Color.clear],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .padding(size * 0.12)
                    }
                    .shadow(color: tint.opacity(hasError ? 0.16 : 0.2), radius: size * 0.12, x: 0, y: size * 0.04)

                if isActive && !isMuted && !hasError {
                    ForEach(0..<3, id: \.self) { index in
                        let levelMultiplier: CGFloat = isUserSpeaking ? 0.26 : 0.18
                        let barHeight = max(
                            10,
                            size * (0.14 + normalizedLevel * levelMultiplier + CGFloat(index) * 0.035)
                        )

                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.74))
                            .frame(width: activeBarWidth, height: barHeight)
                            .offset(x: CGFloat(index - 1) * size * 0.095)
                            .scaleEffect(y: activeBarScale, anchor: .center)
                    }
                } else {
                    Image(systemName: icon)
                        .font(.system(size: iconSize, weight: .bold))
                        .foregroundStyle(.white)
                }

                if isMuted {
                    Image(systemName: "mic.slash.fill")
                        .font(.system(size: max(10, size * 0.17), weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: size * 0.34, height: size * 0.34)
                        .background(Circle().fill(Color.orange))
                        .offset(x: size * 0.32, y: size * 0.32)
                }
            }
            .frame(width: size, height: size)
            .opacity(isMuted ? 0.88 : 1)
            .accessibilityHidden(true)
        }
        .frame(width: size, height: size)
        .compositingGroup()
    }
}
