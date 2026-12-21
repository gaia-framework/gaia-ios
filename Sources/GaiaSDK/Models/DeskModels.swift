import Foundation

public enum DeskSource: String, Codable, Sendable, CaseIterable {
    case contacts, mail, files, destinations
}

public enum DeskKind: String, Codable, Sendable, CaseIterable {
    case contact, draft, send, organize, document, folder, rename, copy, move, edit, compare, summary
}

public enum DeskProvider: String, Codable, Sendable {
    case local, google, microsoft
}

public enum DeskAction: String, Codable, Sendable, CaseIterable {
    case archive, read, unread, label, unlabel, move

    public func available(for provider: DeskProvider) -> Bool {
        switch self {
        case .label, .unlabel: provider == .google
        case .move: provider == .microsoft
        default: provider != .local
        }
    }

    public var needsDestination: Bool {
        self == .move || self == .label || self == .unlabel
    }
}

public enum DeskFormat: String, Codable, Sendable, CaseIterable {
    case text, markdown, docx, googleDoc
}

public enum DeskMailState: String, Codable, Sendable {
    case draft, read, unread
}

public enum DeskDraftStatus: String, Decodable, Sendable {
    case unchanged, changed, unavailable
}

/// Verification details for a recipient selected from GAIA or a connected address book.
public struct DeskRecipientSource: Codable, Equatable, Sendable {
    public let provider: DeskProvider
    public let providerAccountId: String?
    public let id: String
    public let version: String
    public let email: String

    public init?(contact: DeskEntry, provider: DeskProvider, accountID: String?) {
        guard let version = contact.version, let email = contact.email else { return nil }
        self.provider = provider
        providerAccountId = accountID
        id = contact.id
        self.version = version
        self.email = email
        guard valid else { return nil }
    }

    fileprivate var valid: Bool {
        guard id.hasText, version.hasText, email.validAddress else { return false }
        if provider == .local { return providerAccountId == nil && UUID(uuidString: id) != nil }
        return providerAccountId?.hasText == true
    }
}

/// An edit keeps its id and revision. A new operation starts without either.
public struct DeskInput: Codable, Equatable, Sendable {
    public var kind: DeskKind
    public var provider: DeskProvider
    public var providerAccountId: String?
    public var title: String
    public var body: String?
    public var email: String?
    public var otherEmails: [String]?
    public var relationship: String?
    public var importantDate: String?
    public var alias: String?
    public var phone: String?
    public var to: [String]?
    public var cc: [String]?
    public var bcc: [String]?
    public var recipientSources: [DeskRecipientSource]?
    public var resourceId: String?
    public var version: String?
    public var destinationId: String?
    public var format: DeskFormat?
    public var action: DeskAction?
    public var ids: [String]?
    public var attachmentId: String?
    public var sourceDocumentId: String?
    public var replySubject: String?
    public var replyBody: String?
    public var id: String?
    public var revision: Int?

    public init(kind: DeskKind, provider: DeskProvider, title: String) {
        self.kind = kind
        self.provider = provider
        self.title = title
    }

    public var isOutlookReply: Bool {
        provider == .microsoft && resourceId != nil && (kind == .draft || kind == .send)
    }

    /// A draft ID or file reference is never a link to the original message.
    public var originalMessageIDs: [String] {
        guard provider != .local, let account = providerAccountId else { return [] }
        let references: [String]
        switch kind {
        case .send, .draft: references = [resourceId].compactMap { $0 }
        case .organize, .summary: references = ids ?? []
        default: return []
        }
        guard references.count <= 10, references.allSatisfy({
            DeskMessageReference(provider: provider, providerAccountId: account, messageId: $0).valid
        }) else { return [] }
        return references
    }

    public var canPrepare: Bool {
        guard title.validHeader, (id == nil) == (revision == nil),
              (resourceId == nil) == (version == nil), body?.validDeskBody != false,
              provider == .local ? providerAccountId == nil : providerAccountId?.hasText == true
        else { return false }
        if provider == .local {
            guard [.contact, .draft, .document, .compare].contains(kind), destinationId == nil,
                  resourceId == nil || kind == .contact else { return false }
        }
        if resourceId != nil && (resourceId?.hasText != true || version?.hasText != true) { return false }
        guard validContactFields, validSources, validDocumentFields else { return false }
        if [.folder, .rename, .move, .document, .copy].contains(kind), !title.validFileName { return false }
        if let attachmentId {
            guard [.draft, .send].contains(kind), UUID(uuidString: attachmentId) != nil else { return false }
        }
        switch kind {
        case .contact:
            return (email != nil || phone != nil) && email?.validAddress != false && phone?.validHeader != false
                && (alias == nil || (provider == .local && alias?.validHeader == true))
        case .draft, .send:
            guard kind == .draft || (body?.hasText == true && to?.isEmpty == false) else { return false }
            if resourceId != nil && to?.isEmpty != false { return false }
            if isOutlookReply {
                guard to?.count == 1, cc?.isEmpty != false, bcc?.isEmpty != false else { return false }
            }
            let fields = [to, cc, bcc].compactMap { $0 }
            guard fields.allSatisfy({ $0.count <= 25 && $0.allSatisfy(\.validAddress) }) else { return false }
            let recipients = recipientAddresses
            return Set(recipients.map { $0.lowercased() }).count == recipients.count
        case .organize:
            guard let action, action.available(for: provider), hasSelection else { return false }
            return action.needsDestination ? destinationId?.hasText == true : destinationId == nil
        case .document:
            return body?.hasText == true && (format != .googleDoc || provider == .google)
        case .folder: return true
        case .edit: return provider == .google && resourceId != nil && body?.hasText == true
        case .copy, .move: return resourceId != nil && destinationId?.hasText == true
        case .rename: return resourceId != nil
        case .compare:
            guard hasSelection, let ids, ids.count == 2 else { return false }
            return provider == .google || (provider == .local && ids.allSatisfy { UUID(uuidString: $0) != nil })
        case .summary: return hasSelection
        }
    }

    private var recipientAddresses: [String] {
        [to, cc, bcc].compactMap { $0 }.flatMap { $0 }
    }

    private var validSources: Bool {
        guard let sources = recipientSources else { return true }
        if kind == .contact {
            guard provider == .local, sources.count == 1, let source = sources.first else { return false }
            return source.provider != .local && source.valid && source.email == email && alias?.validHeader == true
                && otherEmails == nil
        }
        let addresses = Set(recipientAddresses)
        return [.draft, .send].contains(kind) && (1...25).contains(sources.count)
            && Set(sources.map(\.email)).count == sources.count
            && sources.allSatisfy { $0.valid && addresses.contains($0.email) }
    }

    private var validContactFields: Bool {
        if let others = otherEmails {
            guard kind == .contact, let email, !others.isEmpty, others.count <= (provider == .microsoft ? 2 : 9),
                  others.allSatisfy(\.validAddress),
                  Set(([email] + others).map { $0.lowercased() }).count == others.count + 1 else { return false }
        }
        guard relationship != nil || importantDate != nil else { return true }
        return kind == .contact && provider == .local && relationship?.validHeader != false
            && importantDate?.validDeskDate != false
    }

    private var validDocumentFields: Bool {
        if let sourceDocumentId {
            guard kind == .document, UUID(uuidString: sourceDocumentId) != nil else { return false }
        }
        guard replyBody != nil || replySubject != nil else { return true }
        return kind == .document && provider == .local && replySubject?.validHeader == true
            && replyBody?.validDeskBody == true && replyBody?.hasText == true
    }

    public func matchesAccount(provider: DeskProvider, id: String) -> Bool {
        self.provider == provider && providerAccountId?.utf8.elementsEqual(id.utf8) == true
    }

    public mutating func addRecipient(_ source: DeskRecipientSource) {
        let address = source.email.contactAddressKey
        if resourceId != nil && to?.first?.lowercased() == source.email.lowercased() { return }
        // Selecting a contact already in Cc or Bcc must not also add it to To.
        if !recipientAddresses.contains(where: { $0.contactAddressKey == address }) {
            to = (to ?? []) + [source.email]
        }
        recipientSources = (recipientSources ?? []).filter { $0.email.contactAddressKey != address } + [source]
        retainSelectedSources()
    }

    /// Contact lookups keep their proof. The device picker supplies only an explicitly selected address.
    @discardableResult
    public mutating func addSelectedRecipient(_ contact: DeskEntry, provider: DeskProvider, accountID: String?) -> Bool {
        guard kind == .draft || kind == .send, !isOutlookReply else { return false }
        if resourceId != nil, let address = contact.email, to?.first?.lowercased() == address.lowercased() {
            return false
        }
        if let proof = DeskRecipientSource(contact: contact, provider: provider, accountID: accountID) {
            addRecipient(proof)
            return true
        }
        guard provider == .local, accountID == nil, contact.kind == "device", contact.version == nil,
              let email = contact.email, email.validAddress else { return false }
        if !recipientAddresses.contains(where: { $0.contactAddressKey == email.contactAddressKey }) {
            to = (to ?? []) + [email]
        }
        return true
    }

    /// Preserve the exact address on the proof when only its domain capitalization changed.
    /// Return edit-local history for cut and paste between fields. Only current recipients go on the wire.
    @discardableResult
    public mutating func retainSelectedSources(restoring previous: [DeskRecipientSource] = []) -> [DeskRecipientSource] {
        guard kind == .send || kind == .draft else { return [] }
        let addresses = Set(recipientAddresses.map(\.contactAddressKey))
        var seen = Set<String>()
        let history = ((recipientSources ?? []) + previous).filter {
            seen.insert($0.email.contactAddressKey).inserted
        }
        let retained = history.filter { addresses.contains($0.email.contactAddressKey) }
        let matches = Dictionary(uniqueKeysWithValues: retained.map { ($0.email.contactAddressKey, $0.email) })
        to = to?.map { matches[$0.contactAddressKey] ?? $0 }
        cc = cc?.map { matches[$0.contactAddressKey] ?? $0 }
        bcc = bcc?.map { matches[$0.contactAddressKey] ?? $0 }
        recipientSources = retained.isEmpty ? nil : retained
        return history
    }

    /// Keep verification only for the newly selected sender. Never carry over other recipients.
    public mutating func setReplyRecipient(_ address: String?) {
        guard kind == .draft || kind == .send else { return }
        to = address.map { [$0] }
        cc = nil
        bcc = nil
        retainSelectedSources()
    }

    public mutating func clearProviderRecipients() {
        if resourceId != nil && (kind == .draft || kind == .send) {
            setReplyRecipient(nil)
            return
        }
        guard let recipientSources else { return }
        let bound = Set(recipientSources.filter { $0.provider != .local }.map { $0.email.contactAddressKey })
        func unbound(_ field: [String]?) -> [String]? {
            guard let retained = field?.filter({ !bound.contains($0.contactAddressKey) }), !retained.isEmpty else { return nil }
            return retained
        }
        to = unbound(to)
        cc = unbound(cc)
        bcc = unbound(bcc)
        retainSelectedSources()
    }

    private var hasSelection: Bool {
        guard let ids, !ids.isEmpty, ids.count <= 10, ids.allSatisfy(\.hasText) else { return false }
        return Set(ids).count == ids.count
    }
}

private extension String {
    // The mailbox local part can be case-sensitive. Never silently redirect an edit.
    var contactAddressKey: String {
        guard let split = lastIndex(of: "@") else { return self }
        return String(self[..<split]) + self[split...].lowercased()
    }

    var validFileName: Bool {
        let name = trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.hasSuffix(".") && !name.contains(where: { "\\/:*?\"<>|".contains($0) })
            && name.range(of: #"^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)"#,
                          options: [.caseInsensitive, .regularExpression]) == nil
    }

    var validDeskDate: Bool {
        guard utf8.count == 10 else { return false }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: self) else { return false }
        return formatter.string(from: date) == self
    }

    var sha256Hex: Bool {
        utf8.count == 64 && utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    var hasInvalidLineCharacters: Bool {
        unicodeScalars.contains {
            $0.properties.generalCategory == .control || $0.properties.generalCategory == .format ||
                $0.value == 0xFFFE || $0.value == 0xFFFF
        }
    }

    var validHeader: Bool {
        hasText && utf16.count <= 200 && !hasInvalidLineCharacters
    }

    var validDeskBody: Bool {
        utf16.count <= 32_000 && !unicodeScalars.contains { code in
            switch code.value {
            case 9, 10, 13: false
            case 0x202A...0x202E, 0x2066...0x2069, 0xFFFE, 0xFFFF: true
            default: code.properties.generalCategory == .control
            }
        }
    }

    var hasText: Bool { !trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension String {
    // Match the server's Desk and follow-up schemas, including the final domain label.
    // Use an absolute end anchor so a trailing newline cannot be accepted.
    var validAddress: Bool {
        guard utf16.count <= 254 else { return false }
        let pattern = #"^(?:[A-Za-z0-9_'+-]+\.)*[A-Za-z0-9_'+-]*[A-Za-z0-9_+-]@(?:[A-Za-z0-9][A-Za-z0-9-]*\.)+[A-Za-z]{2,}\z"#
        return range(of: pattern, options: .regularExpression) != nil
    }
}

public struct DeskEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let detail: String
    public private(set) var email: String?
    public private(set) var otherEmails: [String]?
    public let importantDate: String?
    public let relationship: String?
    public let mailState: DeskMailState?
    public let canReply: Bool?
    public let version: String?
    public let kind: String?
    public let phone: String?
    public let alias: String?
    public let followUpEmail: String?

    public init(id: String, title: String, detail: String, email: String? = nil, version: String? = nil,
                kind: String? = nil, phone: String? = nil, alias: String? = nil,
                followUpEmail: String? = nil, otherEmails: [String]? = nil, importantDate: String? = nil,
                relationship: String? = nil, mailState: DeskMailState? = nil, canReply: Bool? = nil) {
        self.id = id
        self.title = title
        self.phone = phone
        self.alias = alias
        self.followUpEmail = followUpEmail
        self.otherEmails = otherEmails
        self.importantDate = importantDate
        self.relationship = relationship
        self.mailState = mailState
        self.canReply = canReply
        self.detail = detail
        self.email = email
        self.version = version
        self.kind = kind
    }
}

public extension DeskEntry {
    var addresses: [String] { [email].compactMap { $0 } + (otherEmails ?? []) }

    /// Keep the proof tied to the selected address, without copying the rest of the address book record.
    func selectingAddress(_ address: String) -> DeskEntry? {
        guard address.validAddress, addresses.contains(address) else { return nil }
        var selected = self
        selected.email = address
        selected.otherEmails = nil
        return selected
    }

    var canStartReply: Bool {
        kind == "mail" && canReply != false && mailState != .draft && version?.hasText == true
            && email?.validAddress == true && id.hasText
    }

    func allowsOrganization(_ action: DeskAction) -> Bool {
        guard kind == "mail", mailState != .draft else { return false }
        return !(mailState == .read && action == .read || mailState == .unread && action == .unread)
    }

    var canTrackReply: Bool {
        guard kind == "mail", mailState != .draft, id.hasText, version?.hasText == true, let followUpEmail else { return false }
        return followUpEmail.validAddress
    }
}

/// An explicitly scheduled, count-only check. A missing unread count is not a zero.
public struct MailBriefing: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let provider: DeskProvider
    public let providerAccountId: String
    public let timeZone: String
    public let localTime: String
    public let lookbackHours: Int
    public let weekdaysOnly: Bool
    public let status: String
    public let checkedAt: String?
    public let unread: Int?
    public let partial: Bool?
}

public struct MailFollowUp: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let provider: DeskProvider
    public let providerAccountId: String
    public let messageId: String
    public let expectedEmail: String
    public let dueAt: String
    public let timeZone: String
    public let status: String
    public let checkedAt: String?
}

public struct DeskSearchResult: Decodable, Sendable {
    public let entries: [DeskEntry]
    public let partial: Bool
}

public struct DeskSnapshot: Decodable, Sendable {
    public let items: [DeskItem]
    public let contacts: [DeskEntry]
}

public struct DeskItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let revision: Int
    public let status: String
    public let createdAt: String
    public let expiresAt: String
    public let input: DeskInput
    public let details: [String]
    public let result: String?
    public let digest: String

    private var fieldsUnderstood = false

    private enum CodingKeys: String, CodingKey {
        case id, revision, status, createdAt, expiresAt, input, details, result, digest
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = try data.decode(String.self, forKey: .id)
        revision = try data.decode(Int.self, forKey: .revision)
        status = try data.decode(String.self, forKey: .status)
        createdAt = try data.decode(String.self, forKey: .createdAt)
        expiresAt = try data.decode(String.self, forKey: .expiresAt)
        input = try data.decode(DeskInput.self, forKey: .input)
        details = try data.decode([String].self, forKey: .details)
        result = try data.decodeIfPresent(String.self, forKey: .result)
        digest = try data.decode(String.self, forKey: .digest)

        // Do not approve a future operation whose fields this version cannot display.
        let fields = try data.nestedContainer(keyedBy: DeskField.self, forKey: .input)
        fieldsUnderstood = fields.allKeys.allSatisfy { DeskField.visible.contains($0.stringValue) }
        if input.recipientSources != nil {
            var sources = try fields.nestedUnkeyedContainer(forKey: DeskField(stringValue: "recipientSources"))
            while !sources.isAtEnd {
                let source = try sources.nestedContainer(keyedBy: DeskField.self)
                if !source.allKeys.allSatisfy({ DeskField.recipient.contains($0.stringValue) }) {
                    fieldsUnderstood = false
                }
            }
        }
    }

    public var expiration: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: expiresAt) ?? ISO8601DateFormatter().date(from: expiresAt)
    }

    public func reviewable(at date: Date) -> Bool {
        guard fieldsUnderstood, status == "pending", let expiration, expiration > date, revision > 0,
              UUID(uuidString: id) != nil, digest.sha256Hex, details.contains(where: \.hasText),
              input.canPrepare else { return false }
        if input.attachmentId != nil || input.kind == .document {
            return attachmentProof != nil
        }
        return true
    }

    /// Both editing and switching between saving and sending replace the pending review in place.
    /// A local draft still needs an explicit mailbox choice before it can be prepared for sending.
    public func revisionInput(at date: Date, mailKind: DeskKind? = nil) -> DeskInput? {
        guard reviewable(at: date) else { return nil }
        var revisionInput = input
        if let mailKind {
            guard [.draft, .send].contains(input.kind), [.draft, .send].contains(mailKind) else { return nil }
            revisionInput.kind = mailKind
        }
        revisionInput.id = id
        revisionInput.revision = revision
        return revisionInput
    }

    struct ArtifactProof {
        let header: String
        let length: Int
        let sha256: String
    }

    /// The artifact header precedes provider-supplied details. Never search arbitrary message text for a hash.
    var attachmentProof: ArtifactProof? {
        let position = (input.provider == .local ? 1 : 0) + (input.recipientSources == nil ? 0 : 1)
        guard details.indices.contains(position) else { return nil }
        let header = details[position]
        guard let marker = header.range(of: " bytes · SHA-256 ", options: .backwards),
              String(header[marker.upperBound...]).sha256Hex,
              let separator = header[..<marker.lowerBound].range(of: " · ", options: .backwards),
              separator.lowerBound > header.startIndex,
              let bytes = Int(header[separator.upperBound..<marker.lowerBound]),
              (1...1_000_000).contains(bytes) else { return nil }
        return ArtifactProof(header: header, length: bytes, sha256: String(header[marker.upperBound...]))
    }

    public func includesAttachment(_ document: DeskItem) -> Bool {
        guard input.attachmentId == document.id, document.downloadable, let proof = attachmentProof,
              let original = document.attachmentProof else { return false }
        return proof.header.utf8.elementsEqual(original.header.utf8)
    }

    /// A provider copy must match the private artifact byte for byte. A private revision can change its content.
    public func copiesOriginal(_ document: DeskItem) -> Bool {
        guard input.kind == .document, input.provider != .local, input.sourceDocumentId == document.id,
              document.downloadable, let proof = attachmentProof, let original = document.attachmentProof else { return false }
        return input.title.utf8.elementsEqual(document.input.title.utf8)
            && input.body?.utf8.elementsEqual((document.input.body ?? "").utf8) == true
            && (input.format ?? .text) == (document.input.format ?? .text)
            && proof.header.utf8.elementsEqual(original.header.utf8)
    }

    /// Copy the reviewed draft without silently changing the sender or dropping its reply binding.
    public var emailCopy: DeskInput? {
        guard fieldsUnderstood, status == "completed", input.kind == .draft, input.canPrepare,
              input.attachmentId == nil || attachmentProof != nil else { return nil }
        var copy = input
        copy.kind = .send
        return copy
    }

    public var separateDraft: DeskInput? {
        guard var copy = emailCopy else { return nil }
        copy.kind = .draft
        return copy
    }

    public var documentCopy: DeskInput? {
        guard fieldsUnderstood, downloadable, input.canPrepare, UUID(uuidString: id) != nil else { return nil }
        var copy = DeskInput(kind: .document, provider: .local, title: input.title)
        copy.sourceDocumentId = id
        copy.format = input.format
        copy.body = input.body
        return copy
    }

    public var attachedDraft: DeskInput? {
        guard documentCopy != nil else { return nil }
        var draft = DeskInput(kind: .draft, provider: .local, title: input.replySubject ?? input.title)
        draft.body = input.replyBody
        draft.attachmentId = id
        return draft
    }

    public var downloadable: Bool {
        status == "completed" && input.provider == .local && input.kind == .document && attachmentProof != nil
    }
}

private struct DeskField: CodingKey {
    static let recipient: Set<String> = ["provider", "providerAccountId", "id", "version", "email"]
    static let visible: Set<String> = [
        "recipientSources",
        "otherEmails", "relationship", "importantDate", "sourceDocumentId", "replySubject", "replyBody",
        "kind", "provider", "providerAccountId", "title", "body", "email", "alias", "phone",
        "to", "cc", "bcc", "resourceId", "version", "destinationId", "format", "action", "ids", "attachmentId",
    ]

    let stringValue: String
    init(stringValue: String) { self.stringValue = stringValue }

    var intValue: Int? { nil }
    init?(intValue: Int) { return nil }
}
