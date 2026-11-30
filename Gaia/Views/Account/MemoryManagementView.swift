import GaiaSDK
import SwiftUI
import UIKit

private enum PendingMemoryAction: Identifiable {
    case delete(Memory)
    case clearAll

    var id: String {
        switch self {
        case .delete(let memory):
            return "delete-\(memory.id)"
        case .clearAll:
            return "clear-all"
        }
    }
}

struct MemoryManagementView: View {
    let services: ServiceBundle

    @StateObject private var viewModel: MemoryManagementViewModel
    @State private var hasLoaded = false
    @State private var editingMemory: Memory?
    @State private var pendingAction: PendingMemoryAction?
    @State private var searchTask: Task<Void, Never>?

    init(services: ServiceBundle) {
        self.services = services
        _viewModel = StateObject(wrappedValue: MemoryManagementViewModel(services: services))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                header
                searchField

                if let mutationError = viewModel.mutationErrorMessage {
                    errorBanner(mutationError) {
                        viewModel.mutationErrorMessage = nil
                    }
                }

                content
                footerActions
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .gaiaReadableContent(maxWidth: 820)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Memory")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            await viewModel.initialLoad()
        }
        .refreshable {
            await viewModel.refresh()
        }
        .onChange(of: viewModel.searchText) { _, _ in
            scheduleSearch()
        }
        .sheet(item: $editingMemory) { memory in
            MemoryEditSheet(
                memory: memory,
                isSaving: viewModel.busyMemoryId == memory.id,
                errorMessage: viewModel.editErrorMessage,
                onCancel: {
                    viewModel.clearMutationError()
                    editingMemory = nil
                },
                onSave: { content in
                    let didSave = await viewModel.updateMemory(memory, content: content)
                    if didSave {
                        editingMemory = nil
                    }
                }
            )
            .interactiveDismissDisabled(viewModel.isMutating)
        }
        .alert(item: $pendingAction) { action in
            switch action {
            case .delete(let memory):
                return Alert(
                    title: Text("Delete memory?"),
                    message: Text("This removes this memory and its search index. This cannot be undone."),
                    primaryButton: .destructive(Text("Delete")) {
                        Task { await viewModel.deleteMemory(memory) }
                    },
                    secondaryButton: .cancel()
                )
            case .clearAll:
                return Alert(
                    title: Text("Clear all memories?"),
                    message: Text("This permanently deletes all \(viewModel.allTotal) memories stored for your account."),
                    primaryButton: .destructive(Text("Clear All")) {
                        Task { await viewModel.clearAllMemories() }
                    },
                    secondaryButton: .cancel()
                )
            }
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "brain.head.profile")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.gaiaAccentIndigo)
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.gaiaAccentIndigo.opacity(0.14))
                )

            VStack(alignment: .leading, spacing: 6) {
                Text("Memory")
                    .font(.title2.weight(.bold))

                Text("Review and control the durable facts GAIA remembers for you.")
                    .font(.subheadline)
                    .foregroundStyle(Color.gaiaMutedText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Label(memoryCountTitle, systemImage: "tray.full")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Capsule(style: .continuous).fill(Color(uiColor: .secondarySystemGroupedBackground)))
                        .overlay(Capsule(style: .continuous).strokeBorder(Color(uiColor: .separator).opacity(0.16), lineWidth: 1))

                    if viewModel.isSummaryLoading {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 8)

            Button {
                Task { await viewModel.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.headline.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color(uiColor: .secondarySystemGroupedBackground)))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isLoading || viewModel.isMutating)
            .accessibilityLabel("Refresh memories")
        }
        .padding(16)
        .memoryCard()
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.gaiaMutedText)

            TextField("Search memories", text: $viewModel.searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(viewModel.isMutating)

            if !viewModel.searchText.isEmpty {
                Button {
                    Task { await viewModel.clearSearch() }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.gaiaMutedText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(12)
        .memoryCard()
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && viewModel.memories.isEmpty {
            HStack(spacing: 12) {
                ProgressView()
                Text("Loading memories...")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 24)
            .memoryCard()
        } else if let pageError = viewModel.pageErrorMessage, viewModel.memories.isEmpty {
            errorBanner(pageError) {
                viewModel.pageErrorMessage = nil
            }
        } else if viewModel.memories.isEmpty {
            ContentUnavailableView(
                viewModel.trimmedSearchText.isEmpty ? "No Memories Yet" : "No Matching Memories",
                systemImage: viewModel.trimmedSearchText.isEmpty ? "brain.head.profile" : "line.3.horizontal.decrease.circle",
                description: Text(viewModel.trimmedSearchText.isEmpty ? "GAIA has not stored any memories yet." : "No memories match your search.")
            )
            .frame(maxWidth: .infinity, minHeight: 240)
            .memoryCard()
        } else {
            LazyVStack(spacing: 12) {
                ForEach(viewModel.memories) { memory in
                    MemoryRow(
                        memory: memory,
                        isBusy: viewModel.busyMemoryId == memory.id,
                        onEdit: {
                            viewModel.clearMutationError()
                            editingMemory = memory
                        },
                        onDelete: {
                            viewModel.clearMutationError()
                            pendingAction = .delete(memory)
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var footerActions: some View {
        if let pageError = viewModel.pageErrorMessage, !viewModel.memories.isEmpty {
            errorBanner(pageError) {
                viewModel.pageErrorMessage = nil
            }
        }

        if viewModel.nextCursor != nil || viewModel.allTotal > 0 {
            VStack(spacing: 10) {
                HStack {
                    Text(viewModel.trimmedSearchText.isEmpty ? "\(viewModel.allTotal) total" : "\(viewModel.total) matching")
                        .font(.footnote)
                        .foregroundStyle(Color.gaiaMutedText)

                    Spacer()

                    if viewModel.nextCursor != nil {
                        Button {
                            Task { await viewModel.loadMore() }
                        } label: {
                            if viewModel.isLoadingMore {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("Load More")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(viewModel.isLoadingMore || viewModel.isMutating)
                    }
                }

                if viewModel.allTotal > 0 {
                    Button(role: .destructive) {
                        pendingAction = .clearAll
                    } label: {
                        HStack {
                            Spacer()
                            if viewModel.busyMemoryId == "clear" {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text("Clear All Memories")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(viewModel.isMutating)
                }
            }
            .padding(14)
            .memoryCard()
        }
    }

    private var memoryCountTitle: String {
        if viewModel.isSummaryLoading && viewModel.allTotal == 0 {
            return "Loading"
        }
        return "\(viewModel.allTotal) \(viewModel.allTotal == 1 ? "memory" : "memories")"
    }

    private func errorBanner(_ message: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .memoryCard()
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            await viewModel.applySearch()
        }
    }
}

private struct MemoryRow: View {
    let memory: Memory
    let isBusy: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(memory.content)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            VStack(alignment: .leading, spacing: 4) {
                Text("Updated \(MemoryDateFormatter.display(memory.updatedAt))")
                Text("Created \(MemoryDateFormatter.display(memory.createdAt))")
            }
            .font(.caption)
            .foregroundStyle(Color.gaiaMutedText)

            HStack(spacing: 10) {
                Button(action: onEdit) {
                    Label("Edit", systemImage: "pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                Button(role: .destructive, action: onDelete) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("Delete", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .disabled(isBusy)
            }
        }
        .padding(16)
        .memoryCard()
    }
}

private struct MemoryEditSheet: View {
    let memory: Memory
    let isSaving: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onSave: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var isEditorFocused: Bool

    init(
        memory: Memory,
        isSaving: Bool,
        errorMessage: String?,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String) async -> Void
    ) {
        self.memory = memory
        self.isSaving = isSaving
        self.errorMessage = errorMessage
        self.onCancel = onCancel
        self.onSave = onSave
        _text = State(initialValue: memory.content)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KeyboardDismissTapView {
                    clearFocus()
                }

                Form {
                    if let errorMessage {
                        Section {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Section {
                        TextEditor(text: $text)
                            .frame(minHeight: 150)
                            .focused($isEditorFocused)
                            .disabled(isSaving)
                            .onChange(of: text) { _, newValue in
                                if newValue.count > MemoryManagementViewModel.maxMemoryLength {
                                    text = String(newValue.prefix(MemoryManagementViewModel.maxMemoryLength))
                                }
                            }

                        HStack {
                            Text("\(text.count)/\(MemoryManagementViewModel.maxMemoryLength)")
                                .foregroundStyle(text.count > MemoryManagementViewModel.maxMemoryLength ? .red : Color.gaiaMutedText)
                            Spacer()
                            Text("Updated \(MemoryDateFormatter.display(memory.updatedAt))")
                                .foregroundStyle(Color.gaiaMutedText)
                        }
                        .font(.caption)
                    } header: {
                        Text("Memory")
                    } footer: {
                        Text("GAIA uses memories as durable facts and preferences across conversations.")
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("Edit Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        clearFocus()
                        onCancel()
                        dismiss()
                    }
                    .disabled(isSaving)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        clearFocus()
                        Task {
                            await onSave(text)
                        }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(isSaving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        clearFocus()
                    }
                }
            }
        }
    }

    private func clearFocus() {
        isEditorFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private struct KeyboardDismissTapView: UIViewRepresentable {
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        let recognizer = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        view.addGestureRecognizer(recognizer)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onTap = onTap
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTap: () -> Void

        init(onTap: @escaping () -> Void) {
            self.onTap = onTap
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            onTap()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UIControl || current is UITextView || current is UITextField {
                    return false
                }
                view = current.superview
            }
            return true
        }
    }
}

private struct MemoryCardModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
            )
    }
}

private extension View {
    func memoryCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(MemoryCardModifier(cornerRadius: cornerRadius))
    }
}

private enum MemoryDateFormatter {
    private static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let iso8601WithFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func display(_ value: String?) -> String {
        guard let value,
              let date = iso8601WithFractionalSeconds.date(from: value) ?? iso8601.date(from: value) else {
            return "Unknown"
        }
        return displayFormatter.string(from: date)
    }
}
