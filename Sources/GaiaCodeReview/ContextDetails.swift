import GaiaSDK
import SwiftUI

/// Focus on the latest request. Run totals and operation history stay in the inspector.
struct ContextDetails: View {
    let context: CodeSession.Activity.Context
    let percent: String
    let model: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let model { Text(verbatim: model).foregroundStyle(.secondary) }
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(percent) used").font(.title2.bold()).monospacedDigit()
                        Text(context.accuracy == "estimated" ? "Estimated" : "Measured")
                            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(context.inputTokens), total: Double(context.usableTokens))
                        .accessibilityHidden(true)
                    ContextTokenRows(context: context)
                    Divider()
                    Text(context.explanation)
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding()
                .textSelection(.enabled)
            }
            .navigationTitle("Context window")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(width: 370, height: 390)
        #else
        .frame(idealWidth: 370, idealHeight: 480)
        .presentationDetents([.medium, .large])
        #endif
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

    public init(session: CodeSession, onPresent: @escaping () -> Void = {}) {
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
                HStack(spacing: 6) {
                    ZStack {
                        Circle().stroke(.quaternary, lineWidth: 2)
                        Circle()
                            .trim(from: 0, to: Double(context.inputTokens) / Double(context.usableTokens))
                            .stroke(.tint, style: .init(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 16, height: 16)
                    Text(verbatim: percent).font(.caption.monospacedDigit().weight(.medium))
                }
                .fixedSize().frame(minWidth: 44, minHeight: activityHitHeight).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Inspect last request context")
            .accessibilityValue(context.accuracy == "estimated" ? "Estimated \(percent)" : percent)
            .accessibilityIdentifier("code.run.context")
            .onChange(of: turn.activity?.id) { showingContext = false }
            .help("Last request used \(percent) of available context")
            .popover(isPresented: $showingContext) {
                ContextDetails(context: context, percent: percent, model: turn.model)
            }
        }
    }
}
