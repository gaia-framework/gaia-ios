import GaiaSDK
import SwiftUI
import UIKit

struct DeviceEnrollmentView: View {
    @ObservedObject var viewModel: ConnectedDevicesViewModel
    private var runtime: ConnectedDeviceRuntime? { viewModel.runtimeCatalog.first { $0.name == viewModel.enrollmentForm.runtimeName } }
    private var transports: [String] {
        runtime?.supportedTransports ?? runtime?.transport.map { [$0] } ?? ["local_agent_websocket", "mqtt", "usb_serial_bridge", "embedded_http"]
    }

    var body: some View {
        NavigationStack {
            Group {
                if let result = viewModel.createdEnrollment {
                    DevicePairingCodeView(
                        code: result.userCode,
                        expiresAt: date(result.enrollment.expiresAt),
                        command: viewModel.enrollmentCommand,
                        deviceName: result.enrollment.requestedLabel,
                        isCancelling: viewModel.enrollmentActionId != nil,
                        errorMessage: viewModel.errorMessage,
                        onCancel: {
                            Task {
                                await viewModel.cancelEnrollment(result.enrollment)
                                if viewModel.errorMessage == nil { viewModel.closeEnrollment() }
                            }
                        }
                    )
                    .gaiaReadableContent()
                } else {
                    Form {
                        if let error = viewModel.enrollmentError {
                            Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                        }
                        Section("Device") {
                            TextField("Label", text: $viewModel.enrollmentForm.label)
                            Picker("Runtime", selection: Binding(get: { runtime?.name ?? "__custom__" }, set: { value in viewModel.chooseRuntime(value == "__custom__" ? "" : value) })) {
                                Text("Custom Runtime").tag("__custom__")
                                ForEach(viewModel.runtimeCatalog) { Text($0.displayName).tag($0.name) }
                            }
                            if runtime == nil { TextField("Runtime name", text: $viewModel.enrollmentForm.runtimeName).textInputAutocapitalization(.never).autocorrectionDisabled() }
                            TextField("Device kind", text: $viewModel.enrollmentForm.deviceKind).textInputAutocapitalization(.never).autocorrectionDisabled()
                            TextField("Device name", text: $viewModel.enrollmentForm.deviceName).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Picker("Transport", selection: $viewModel.enrollmentForm.transport) {
                                ForEach(transports, id: \.self) { Text(Self.transportName($0)).tag($0) }
                            }
                            if viewModel.enrollmentForm.transport == "mqtt" {
                                LabeledContent("MQTT Provider", value: runtime?.mqttProvider == "azure_event_grid" ? "Azure Event Grid" : "Deployment-configured MQTT")
                            }
                            Picker("Expires In", selection: $viewModel.enrollmentForm.expiresInMinutes) {
                                ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
                            }
                        }.disabled(viewModel.isCreatingEnrollment)
                        Section {
                            Button { Task { await viewModel.createEnrollment() } } label: {
                                if viewModel.isCreatingEnrollment { ProgressView() }
                                else { Label("Create Code", systemImage: "plus") }
                            }.disabled(viewModel.isCreatingEnrollment)
                        }
                    }
                    .gaiaReadableListContent()
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Enroll Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { viewModel.closeEnrollment() }.disabled(viewModel.isCreatingEnrollment) } }
            .interactiveDismissDisabled(viewModel.isCreatingEnrollment)
        }
    }

    static func transportName(_ value: String) -> String {
        switch value {
        case "local_agent_websocket": return "Local-agent WebSocket"
        case "mqtt": return "MQTT"
        case "usb_serial_bridge": return "USB Serial Bridge"
        case "embedded_http": return "Embedded HTTP"
        default: return value
        }
    }
    private func date(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

/// Shared by the enrollment flow and local layout previews; no enrollment operations occur here.
struct DevicePairingCodeView: View {
    let code: String
    let expiresAt: Date?
    let command: String?
    let deviceName: String?
    let isCancelling: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    @State private var copied: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let expired = expiresAt.map { $0 <= context.date } ?? true
            Form {
                Section {
                    VStack(spacing: 16) {
                        Image(systemName: expired ? "clock.badge.exclamationmark" : "link")
                            .font(.title2).foregroundStyle(expired ? Color.orange : Color.accentColor)
                            .frame(width: 52, height: 52)
                            .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                        VStack(spacing: 8) {
                            Text(expired ? "Pairing code expired" : "Ready to pair")
                                .font(.headline)
                            if let deviceName, !deviceName.isEmpty {
                                Text(deviceName).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        if expired {
                            Text("Close this screen and create a new code to continue.")
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        } else {
                            Text(code).font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                                .tracking(2).lineLimit(1).minimumScaleFactor(0.6)
                                .accessibilityLabel("Pairing code").accessibilityValue(code)
                            if let expiresAt {
                                HStack(spacing: 4) {
                                    Image(systemName: "clock")
                                    Text("Expires in")
                                    Text(expiresAt, style: .timer).monospacedDigit()
                                }.font(.caption).foregroundStyle(.secondary).fixedSize()
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel("Code expires at \(expiresAt.formatted(date: .omitted, time: .shortened))")
                            }
                        }
                        Button { copy(code, kind: "code") } label: {
                            Label(copied == "code" ? "Code Copied" : "Copy Code", systemImage: copied == "code" ? "checkmark" : "doc.on.doc")
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }.buttonStyle(.borderedProminent).disabled(expired || isCancelling)
                    }.frame(maxWidth: .infinity).padding(.vertical, 12)
                } footer: {
                    Text(expired ? "This code can no longer connect a device." : "Use this one-time code on the device you want to connect. Keep it private.")
                }

                if let command {
                    Section {
                        Button { copy(command, kind: "command") } label: {
                            Label(copied == "command" ? "Command Copied" : "Copy Setup Command", systemImage: copied == "command" ? "checkmark" : "terminal")
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }.buttonStyle(.bordered).disabled(expired || isCancelling)
                        DisclosureGroup("View command") {
                            Text(command).font(.caption.monospaced())
                                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
                        }
                    } header: { Text("On Your Device") } footer: {
                        Text(expired ? "Create a new code before running device setup." : "Paste this command into a terminal on the device running GAIA. It includes the server address and pairing code.")
                    }
                }

                Section {
                    Button(role: .destructive, action: onCancel) {
                        HStack(spacing: 10) {
                            if isCancelling { ProgressView().tint(.red) }
                            else { Image(systemName: "xmark.circle") }
                            Text(isCancelling ? "Cancelling…" : "Cancel Pairing Code")
                        }.foregroundStyle(expired ? Color.secondary : Color.red).frame(minHeight: 28)
                    }.disabled(isCancelling || expired)
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.orange)
                    }
                } footer: {
                    Text(expired ? "The expired code does not need to be cancelled." : "Closing this screen leaves the code valid until it expires. Cancel it to prevent pairing.")
                }
            }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(3)); copied = nil } catch { /* A new selection restarts the expiry timer. */ }
        }
    }

    private func copy(_ value: String, kind: String) {
        guard let expiresAt, expiresAt > .now, !isCancelling else { return }
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: value]], options: [.localOnly: true, .expirationDate: expiresAt])
        copied = kind
    }
}
