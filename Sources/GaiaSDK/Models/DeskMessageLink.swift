import Foundation

struct DeskMessageReference: Encodable {
    let provider: DeskProvider
    let providerAccountId: String
    let messageId: String

    var valid: Bool {
        guard !providerAccountId.isEmpty, providerAccountId.utf16.count <= 200,
              providerAccountId.trimmingCharacters(in: .whitespacesAndNewlines) == providerAccountId,
              !providerAccountId.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              !messageId.isEmpty else { return false }
        switch provider {
        case .local: return false
        case .google: return messageId.utf8.count <= 64 && messageId.allSatisfy { $0.isASCII && $0.isHexDigit }
        case .microsoft:
            return messageId.utf8.count <= 512 && messageId != "." && messageId != ".."
                && messageId.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_=+@.~!-".contains($0)) }
        }
    }
}

struct DeskMessageLinkResponse: Decodable {
    let url: String

    /// The service verifies membership in the selected mailbox. The client accepts only a read view.
    func readURL(for reference: DeskMessageReference) -> URL? {
        guard let link = URL(string: url, encodingInvalidCharacters: false),
              let parts = URLComponents(url: link, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host, url.hasPrefix("https://" + host + "/") else { return nil }
        switch reference.provider {
        case .local: return nil
        case .google:
            guard host == "mail.google.com", parts.percentEncodedPath == "/mail/u/",
                  parts.percentEncodedFragment == "all/" + reference.messageId,
                  let query = parts.queryItems, query.count == 1, query[0].name == "authuser",
                  let address = query[0].value, address.validAddress else { return nil }
        case .microsoft:
            guard ["outlook.office.com", "outlook.office365.com", "outlook.live.com"].contains(host),
                  parts.fragment == nil, isOutlookReadView(parts) else { return nil }
        }
        return link
    }

    private func isOutlookReadView(_ parts: URLComponents) -> Bool {
        if parts.percentEncodedPath == "/owa/" {
            guard let query = parts.queryItems, query.count == 2 else { return false }
            return query.contains { $0.name == "ItemID" && $0.value?.isEmpty == false }
                && query.contains(URLQueryItem(name: "viewmodel", value: "ReadMessageItem"))
        }
        return parts.query == nil && parts.percentEncodedPath.range(
            of: #"^/mail/deeplink/read/(?:[A-Za-z0-9_+=-]|%2F|%2B|%3D)+/?\z"#,
            options: [.caseInsensitive, .regularExpression]
        ) != nil
    }
}
