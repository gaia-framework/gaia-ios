import GaiaSDK
import SwiftUI

/// Focus on the latest request. Run totals and operation history stay in the inspector.
struct ContextDetails: View {
    let context: CodeSession.Activity.Context
    let percent: String
    let model: String?
    var agentName: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder private var usage: some View {
        Text("\(percent) used")
            .font(.title2.bold())
            .monospacedDigit()
            .accessibilityIdentifier("code.context.usage")
        Text(context.accuracy == "estimated" ? "Estimated" : "Measured")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let agentName {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(agentName, systemImage: "person")
                            .font(.headline)
                            .accessibilityIdentifier("code.context.agent")
                        if let model { Text(verbatim: model).foregroundStyle(.secondary) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else if let model {
                    Text(verbatim: model).foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) { usage }
                    VStack(alignment: .leading, spacing: 4) { usage }
                }
                ProgressView(value: Double(context.inputTokens), total: Double(context.usableTokens))
                    .accessibilityHidden(true)
                ContextTokenRows(context: context)
                    .labeledContentStyle(ContextRowStyle())
                Divider()
                Text(context.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding()
            .textSelection(.enabled)
        }
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text("Context window").font(.headline)
                Spacer()
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            Divider()
            details
        }
        .frame(width: 380, height: 352)
        #else
        NavigationStack {
            details
                .navigationTitle("Context window")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .frame(idealWidth: 370, idealHeight: 480)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        #endif
    }
}

private struct ContextRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        // A localized timestamp or a large token budget can outgrow a narrow popover.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                configuration.label.foregroundStyle(.secondary)
                Spacer(minLength: 12)
                configuration.content
            }
            VStack(alignment: .leading, spacing: 3) {
                configuration.label.foregroundStyle(.secondary)
                configuration.content
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct ContextTokenRows: View {
    let context: CodeSession.Activity.Context

    var body: some View {
        Group {
            LabeledContent(context.accuracy == "estimated" ? "Estimated input" : "Input",
                           value: context.inputTokens.formatted())
            LabeledContent("Usable input", value: context.usableTokens.formatted())
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Usable input")
                .accessibilityValue(context.usableTokens.formatted())
                .accessibilityIdentifier("code.context.usable")
            LabeledContent("Reserved for output", value: context.reservedOutputTokens.formatted())
            LabeledContent("Context window", value: context.windowTokens.formatted())
            if let date = context.timestamp {
                LabeledContent("Captured", value: date.formatted(date: .abbreviated, time: .standard))
            }
        }
        .monospacedDigit()
    }
}

extension CodeSession.Activity.Context {
    var explanation: LocalizedStringKey {
        accuracy == "estimated"
            ? "Estimated input for the last model request, as a share of the window available after reserving output."
            : "Measured input budget for the last request. Includes instructions, tools and any allowance for compaction."
    }
}

public struct CodeContextIndicator: View {
    private let session: CodeSession
    private let onPresent: () -> Void
    @State private var showingContext = false
    @Environment(\.colorSchemeContrast) private var contrast

    public init(session: CodeSession, onPresent: @escaping () -> Void = { /* A standalone view has no composer to unfocus. */ }) {
        self.session = session
        self.onPresent = onPresent
    }

    public var body: some View {
        if let turn = session.history?.last, let context = turn.activity?.latestContext,
           let percent = context.percentage {
            Button {
                onPresent()
                showingContext = true
            } label: {
                ZStack {
                    Circle().stroke(.secondary.opacity(contrast == .increased ? 0.8 : 0.4), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: Double(context.inputTokens) / Double(context.usableTokens))
                        .stroke(.tint, style: .init(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 16, height: 16)
                .frame(width: activityHitHeight, height: activityHitHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Inspect last request context")
            .accessibilityValue(context.accuracy == "estimated" ? "Estimated \(percent)" : percent)
            .accessibilityIdentifier("code.run.context")
            .onChange(of: turn.activity?.id) { showingContext = false }
            .help("Show context window · \(percent) used")
            .popover(isPresented: $showingContext) {
                ContextDetails(context: context, percent: percent, model: turn.model)
            }
        }
    }
}
