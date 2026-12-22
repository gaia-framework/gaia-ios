import Foundation
import GaiaSDK

struct DeskAccount: Identifiable, Equatable {
    let provider: DeskProvider
    let accountId: String
    let label: String
    let grants: Set<String>

    var id: String { provider.rawValue + ":" + accountId }
    var name: String { "\(label) · \(provider.name)" }
    var mail: String { provider == .google ? "gmail" : "outlook" }
    var drive: String { provider == .google ? "drive" : "onedrive" }

    static func permitsReview(_ input: DeskInput, account: Self?, connected: [Self]) -> Bool {
        if input.provider != .local {
            guard let account, connected.contains(account), account.permits(input) else { return false }
        }
        return (input.recipientSources ?? []).allSatisfy { source in
            if source.provider == .local { return true }
            guard let id = source.providerAccountId else { return false }
            return connected.contains {
                $0.provider == source.provider && $0.accountId.utf8.elementsEqual(id.utf8) && $0.canRead(.contacts)
            }
        }
    }

    func canRead(_ source: DeskSource) -> Bool {
        switch source {
        case .contacts: grants.contains("contacts.read")
        case .mail, .destinations: grants.contains(mail + ".read")
        case .files: grants.contains(drive + ".read")
        }
    }

    var allowsCustomFolder: Bool {
        canRead(.files) && grants.contains(provider == .google ? "drive.create" : "onedrive.write")
    }

    func permits(_ input: DeskInput) -> Bool {
        guard input.matchesAccount(provider: provider, id: accountId), allows(input.kind) else { return false }
        if input.kind == .document || input.kind == .folder {
            return input.destinationId == nil ? grants.contains(drive + ".create") : allowsCustomFolder
        }
        if input.resourceId != nil && input.kind == .contact { return provider == .google && canRead(.contacts) }
        if input.resourceId != nil && [.send, .draft].contains(input.kind) { return canRead(.mail) }
        return true
    }

    func allows(_ kind: DeskKind) -> Bool {
        switch kind {
        case .contact: grants.contains("contacts.write")
        case .draft: grants.contains(mail + ".drafts")
        case .send: grants.contains(mail + ".send")
        case .organize: grants.contains(mail + ".organize") && canRead(.mail)
        case .document, .folder: grants.contains(drive + ".create") || allowsCustomFolder
        case .rename, .move: provider == .microsoft && grants.contains(drive + ".write") && canRead(.files)
        case .copy: grants.contains(drive + ".write") && canRead(.files)
        case .edit: provider == .google && grants.contains("drive.write") && canRead(.files)
        case .compare: provider == .google && canRead(.files)
        case .summary: canRead(.mail)
        }
    }
}

extension DeskKind {
    var isEmail: Bool { self == .send || self == .draft }

    var title: String {
        switch self {
        case .contact: "Contact"
        case .draft: "Email draft"
        case .send: "Send email"
        case .organize: "Organize mail"
        case .document: "New document"
        case .folder: "New folder"
        case .rename: "Rename"
        case .copy: "Copy"
        case .move: "Move"
        case .edit: "Replace document text"
        case .compare: "Compare two files"
        case .summary: "Summarize mail"
        }
    }

    var symbol: String {
        switch self {
        case .contact: "person.crop.circle"
        case .draft: "square.and.pencil"
        case .send: "paperplane"
        case .organize: "archivebox"
        case .document: "doc.badge.plus"
        case .folder: "folder.badge.plus"
        case .rename: "pencil"
        case .copy: "doc.on.doc"
        case .move: "folder"
        case .edit: "doc.text"
        case .compare: "rectangle.split.2x1"
        case .summary: "text.alignleft"
        }
    }
}

extension DeskProvider {
    var name: String {
        switch self {
        case .local: "Private in GAIA"
        case .google: "Google"
        case .microsoft: "Microsoft"
        }
    }
}

extension DeskFormat {
    var name: String {
        switch self {
        case .docx: "Word (.docx)"
        case .googleDoc: "Google Docs"
        case .markdown: "Markdown (.md)"
        case .text: "Plain text (.txt)"
        }
    }
}

extension DeskItem {
    var savedDate: String {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = precise.date(from: createdAt) ?? ISO8601DateFormatter().date(from: createdAt)
        return date.map { Self.localTimestamp($0) } ?? createdAt
    }

    static func localTimestamp(_ date: Date, zone: TimeZone = .autoupdatingCurrent) -> String {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day().year().hour().minute().timeZone(.specificName(.short))
        style.timeZone = zone
        return date.formatted(style)
    }

    var stateLabel: String {
        switch status {
        case "pending": expiration.map { $0 <= Date() } == true ? "Expired" : "Needs review"
        case "dispatching": "In progress"
        case "completed": "Completed"
        case "cancelled": "Canceled"
        case "failed": "Failed"
        default: "Outcome unknown"
        }
    }

    var button: String {
        switch input.kind {
        case .edit: return "Replace text in Google Docs"
        case .contact: return input.resourceId == nil ? "Save contact" : "Update contact"
        case .document:
            switch input.provider {
            case .local: return "Save private copy"
            case .google: return "Create in Google Drive"
            case .microsoft: return "Create in OneDrive"
            }
        case .draft:
            switch input.provider {
            case .local: return "Keep in GAIA"
            case .google: return "Save to Gmail drafts"
            case .microsoft: return "Save to Outlook drafts"
            }
        case .organize: return "\(input.action?.title ?? "Organize") (\(input.ids?.count ?? 0))"
        case .folder: return "Create folder"
        default: return input.kind.title
        }
    }
}

extension DeskAction {
    var title: String {
        switch self {
        case .read: "Mark as read"
        case .unread: "Mark as unread"
        case .archive: "Archive"
        case .label: "Apply label"
        case .unlabel: "Remove label"
        case .move: "Move to folder"
        }
    }
}

@MainActor
final class DeskModel: ObservableObject {
    @Published private(set) var snapshot: DeskSnapshot?
    @Published private(set) var accounts: [DeskAccount] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var partial = false

    let api: DeskClient
    private let client: GaiaClient
    private let authority: UUID?
    private var request = UUID()

    init(client: GaiaClient) {
        self.client = client
        authority = (client as? APIClient)?.authorizationGeneration
        api = client.desk
    }

    var insights: InsightsClient { client.insights }

    var current: Bool { authority == (client as? APIClient)?.authorizationGeneration }

    func account(for input: DeskInput) -> DeskAccount? {
        accounts.first { input.matchesAccount(provider: $0.provider, id: $0.accountId) }
    }

    /// Never open an earlier mailbox's link after refresh, disconnection or a session change.
    func messageLink(account: DeskAccount, messageID: String) async throws -> URL {
        guard current, account.canRead(.mail), accounts.contains(account) else { throw DeskError.unavailable }
        let token = request
        let link = try await api.messageLink(provider: account.provider, account: account.accountId, messageID: messageID)
        try Task.checkCancellation()
        guard current, token == request, accounts.contains(account) else { throw DeskError.unavailable }
        return link
    }

    /// A draft may outlive a connection or its permission to send. Recheck the exact mailbox.
    func verifyMailbox(_ input: DeskInput) async throws {
        guard [.draft, .send].contains(input.kind) else { return }
        try await verifyAccess(input, reviewedAccount: account(for: input))
    }

    /// A private draft can still depend on a connected address book. Fetch each involved
    /// provider once, without waiting for unrelated services.
    func verifyAccess(_ input: DeskInput, reviewedAccount: DeskAccount?) async throws {
        guard current, DeskAccount.permitsReview(input, account: reviewedAccount, connected: accounts) else {
            throw DeskError.unavailable
        }
        var providers = Set((input.recipientSources ?? []).map(\.provider))
        providers.insert(input.provider)
        var connected: [DeskAccount] = []
        for provider in providers where provider != .local {
            try Task.checkCancellation()
            guard current else { throw DeskError.unavailable }
            connected += try await fetchAccounts(provider)
        }
        try Task.checkCancellation()
        guard current, DeskAccount.permitsReview(input, account: reviewedAccount, connected: accounts),
              DeskAccount.permitsReview(input, account: reviewedAccount, connected: connected) else {
            throw DeskError.unavailable
        }
    }

    private static func googleAccounts(_ response: GoogleIntegrationAccountsResponse) -> [DeskAccount] {
        response.accounts.compactMap { row in
            guard row.provider == "google", !row.reconnectRequired, row.revocationPending != true else { return nil }
            return DeskAccount(provider: .google, accountId: row.id, label: row.label,
                               grants: Set(row.enabledCapabilities).intersection(row.grantedCapabilities))
        }
    }

    private static func microsoftAccounts(_ response: MicrosoftIntegrationAccountsResponse) -> [DeskAccount] {
        response.accounts.compactMap { row in
            guard row.provider == "microsoft", !row.reconnectRequired, row.revocationPending != true else { return nil }
            return DeskAccount(provider: .microsoft, accountId: row.id, label: row.label,
                               grants: Set(row.enabledCapabilities).intersection(row.grantedCapabilities))
        }
    }

    func clear() {
        request = UUID()
        snapshot = nil
        accounts = []
        loading = false
        error = nil
        partial = false
    }

    func load() async {
        guard current else { clear(); return }
        let token = UUID()
        request = token
        loading = true
        partial = false
        defer { if request == token { loading = false } }
        do {
            async let google: Void = loadAccounts(.google, token: token)
            async let microsoft: Void = loadAccounts(.microsoft, token: token)
            let response = try await api.snapshot()
            guard current, request == token, !Task.isCancelled else { return }
            snapshot = response
            error = nil
            _ = await (google, microsoft)
        } catch {
            guard request == token, !Task.isCancelled else { return }
            clear()
            self.error = "Desk couldn’t be loaded. Check your connection and that your server supports Desk."
        }
    }

    private func fetchAccounts(_ provider: DeskProvider) async throws -> [DeskAccount] {
        switch provider {
        case .google: try await Self.googleAccounts(client.integrations.googleAccounts())
        case .microsoft: try await Self.microsoftAccounts(client.integrations.microsoftAccounts())
        case .local: []
        }
    }

    /// Publish each provider independently so a slow mailbox cannot block unrelated accounts.
    private func loadAccounts(_ provider: DeskProvider, token: UUID) async {
        let rows = try? await fetchAccounts(provider)
        guard current, request == token, !Task.isCancelled else { return }
        if rows == nil { partial = true }
        let retained = accounts.filter { $0.provider != provider }
        let updated = rows ?? []
        accounts = provider == .google ? updated + retained : retained + updated
    }
}
