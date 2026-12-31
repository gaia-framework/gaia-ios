#if os(macOS)
import Foundation
import Security

@objc(GaiaLocalAgentStatus)
private protocol AgentHandshake {
    func status(_ version: Int, reply: @escaping (String, String) -> Void)
    func requestUpdateCheck(_ version: Int, reply: @escaping (String, String) -> Void)
}

/// No app session, personal data or repository paths cross this local channel.
public enum LocalAgentStatusClient {
    public static func check() async -> String { await contact(updates: false) }
    public static func requestUpdateCheck() async -> String { await contact(updates: true) }

    private static func contact(updates: Bool) async -> String {
        guard let team = signedTeam() else { return "A signed desktop build is required to check Local Agent status." }
        let connection = NSXPCConnection(machServiceName: "org.gaiaframework.LocalAgent.status")
        connection.remoteObjectInterface = NSXPCInterface(with: AgentHandshake.self)
        connection.setCodeSigningRequirement(
            "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"org.gaiaframework.LocalAgent\"")
        let result = await withCheckedContinuation { (reply: CheckedContinuation<String, Never>) in
            let request = StatusRequest(reply)
            connection.resume()
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in request.finish(nil) }
            guard let service = proxy as? AgentHandshake else { request.finish(nil); return }
            let response: (String, String) -> Void = { version, state in
                guard connection.effectiveUserIdentifier == geteuid() else { request.finish(nil); return }
                if updates {
                    request.finish(state == "requested"
                        ? "Update check requested. Review availability and installation in the Local Agent menu."
                        : "This installation doesn’t offer update checks. Contact your administrator.")
                    return
                }
                request.finish(message(version: version, state: state))
            }
            if updates { service.requestUpdateCheck(1, reply: response) }
            else { service.status(1, reply: response) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { request.finish(nil) }
        }
        connection.invalidate()
        return result
    }

    static func message(version: String, state: String) -> String? {
        if state == "unsupported" { return "Update GAIA Local Agent to check its status." }
        guard version.range(of: #"^[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}$"#, options: .regularExpression) != nil,
              ["idle","starting","connecting","connected","registered","disconnected","disconnecting",
               "reconnecting","configuring","attention","error","stopped","unknown"].contains(state)
        else { return nil }
        return "GAIA Local Agent \(version) · \(state.capitalized)"
    }

    private static func signedTeam() -> String? {
        var process: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &process) == errSecSuccess, let process,
              SecCodeCopyStaticCode(process, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return team
    }
}

private final class StatusRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var reply: CheckedContinuation<String, Never>?

    init(_ reply: CheckedContinuation<String, Never>) { self.reply = reply }

    func finish(_ value: String?) {
        let continuation = lock.withLock {
            defer { reply = nil }
            return reply
        }
        continuation?.resume(returning: value ?? "Local Agent unavailable. Check login startup in the Local Agent menu. Remote sessions remain available.")
    }
}
#endif
