import GaiaSDK
import SwiftUI

/// A response from a dismissed or backgrounded request must never reveal a code.
struct AssistantPairingState {
    enum Notice { case expired, hidden, failed }
    private(set) var request: UUID?
    private(set) var result: CodePairing?
    private(set) var notice: Notice?

    mutating func begin() {
        guard request == nil, result == nil else { return }
        notice = nil
        request = UUID()
    }

    mutating func finish(_ issued: CodePairing?, for id: UUID, now: Date = .now) {
        guard request == id else { return }
        request = nil
        guard let issued, let expiration = issued.expiration, expiration > now,
              !issued.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            notice = .failed
            return
        }
        result = issued
    }

    mutating func hide() {
        guard request != nil || result != nil else { return }
        request = nil
        result = nil
        notice = .hidden
    }

    mutating func expire(at expiration: Date) {
        guard result?.expiration == expiration else { return }
        result = nil
        notice = .expired
    }
}

struct PairCodeDevice: View {
    let api: CodeSessionsClient
    let address: String?
    let authority: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pairing = AssistantPairingState()
    @State private var copied: CopyTarget?

    private enum CopyTarget { case address, code }

    private var isCurrent: Bool {
        phase == .active && authority == OAuthCredentialState.shared.currentAuthority
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "laptopcomputer.and.iphone")
                                .font(.largeTitle)
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                        Text("In GAIA Code, open **Pair with GAIA**. Enter this API address and a one-time code.")
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 0, trailing: 8))
                }
                if let address {
                    Section("1. API address") {
                        HStack(spacing: 12) {
                            // Allow character wrapping without adding visible hyphens to a hostname.
                            Text(verbatim: address.map(String.init).joined(separator: "\u{200B}"))
                                .accessibilityLabel(Text(verbatim: address))
                                .environment(\.layoutDirection, .leftToRight)
                                .font(.callout.monospaced())
                                .fixedSize(horizontal: false, vertical: true)
                                .privacySensitive()
                            Spacer(minLength: 0)
                            Button {
                                copy(address, target: .address, until: .now.addingTimeInterval(300))
                            } label: {
                                Image(systemName: copied == .address ? "checkmark" : "doc.on.doc")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(copied == .address ? "Address copied" : "Copy API address")
                        }
                    }
                    Section {
                        if isCurrent, let result = pairing.result, let expires = result.expiration, expires > .now {
                            issued(result, expires: expires)
                        } else if pairing.request != nil {
                            ProgressView("Creating a code…")
                                .frame(maxWidth: .infinity, minHeight: 52)
                        } else {
                            issueControls
                        }
                    } header: {
                        Text("2. One-time code")
                    } footer: {
                        Text("Only pair a device you trust. It will have access to your coding sessions and permitted repository actions.")
                    }
                } else {
                    Section {
                        Label("This server needs an HTTPS API address ending in /api/v1 to pair with GAIA Code.",
                              systemImage: "exclamationmark.triangle")
                    }
                }
            }
            .navigationTitle("Pair GAIA Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationSizing(.form)
        .onChange(of: phase) {
            if phase != .active {
                pairing.hide()
                copied = nil
            }
        }
        .task(id: pairing.request) {
            guard let id = pairing.request, isCurrent else { return }
            let issued = try? await api.issuePairing()
            guard !Task.isCancelled, isCurrent else { return }
            pairing.finish(issued, for: id)
        }
        .task(id: pairing.result?.expiresAt) {
            guard let expiration = pairing.result?.expiration else { return }
            do { try await Task.sleep(for: .seconds(max(0, expiration.timeIntervalSinceNow))) }
            catch { return }
            pairing.expire(at: expiration)
            copied = nil
        }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
    }

    private var issueControls: some View {
        VStack(spacing: 12) {
            switch pairing.notice {
            case .failed:
                Label("Couldn’t create a code. Check your connection and pairing access, then try again.",
                      systemImage: "exclamationmark.triangle")
            case .expired:
                Label("This code expired. Create a new one to pair.", systemImage: "clock.badge.exclamationmark")
            case .hidden:
                Label("Code hidden for privacy. Create a new one to continue.", systemImage: "lock")
            case nil: EmptyView()
            }
            Button {
                guard isCurrent else { return }
                pairing.begin()
            } label: {
                Text(pairing.notice == .failed ? "Try again" : "Create pairing code")
                    .fontWeight(.semibold)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!isCurrent)
            .accessibilityIdentifier("code.createPairing")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }

    private func issued(_ pairing: CodePairing, expires: Date) -> some View {
        VStack(spacing: 14) {
            Text(verbatim: pairing.code)
                .environment(\.layoutDirection, .leftToRight)
                .font(.title.monospaced().weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .privacySensitive()
            HStack(spacing: 5) {
                Image(systemName: "timer").accessibilityHidden(true)
                Text("Expires in \(expires, style: .timer)").monospacedDigit()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Button {
                copy(pairing.code, target: .code, until: expires)
            } label: {
                Label(copied == .code ? "Copied" : "Copy code",
                      systemImage: copied == .code ? "checkmark" : "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    private func copy(_ value: String, target: CopyTarget, until expiration: Date) {
        guard isCurrent, expiration > .now else { return }
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: value]],
                                     options: [.localOnly: true, .expirationDate: expiration])
        copied = target
    }
}
