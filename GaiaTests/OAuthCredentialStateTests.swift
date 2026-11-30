import GaiaSDK
import XCTest
@testable import Gaia

final class OAuthCredentialStateTests: XCTestCase {
    func testAccountLinkErrorPreservesLiteralPlusAndDecodesFormSpacesOnce() throws {
        for base in ["com.gaiaframework.gaia:/account-access/callback", "https://example.test/account-access/native/ios/callback"] {
            let url = try XCTUnwrap(URL(string: base + "?linkStatus=error&error=Try+a%2Bb%40example.org%20%26+keep+%252B.&linkProvider=apple"))
            let result = AccountLinkCallback(url)
            XCTAssertEqual(result.provider, "apple")
            XCTAssertEqual(result.status, "error")
            XCTAssertEqual(result.errorMessage, "Try a+b@example.org & keep %2B.")
        }
    }

    func testSelfHostedLinkRequiresExplicitSuccessForTheRequestedProvider() throws {
        func check(_ query: String) throws {
            let url = try XCTUnwrap(URL(string: ServerProfile.accountReturn + "?client_state=example" + query))
            try AccountLinkCallback(url).validate(for: .apple)
        }
        XCTAssertNoThrow(try check("&linkProvider=apple&linkStatus=success"))
        for query in ["", "&linkStatus=success", "&linkProvider=apple", "&linkProvider=apple&linkStatus=pending",
                      "&linkProvider=google&linkStatus=success"] {
            XCTAssertThrowsError(try check(query)) { error in
                guard case NetworkError.invalidResponse = error else { return XCTFail("Expected an incomplete or mismatched return") }
            }
        }
        XCTAssertThrowsError(try check("&linkProvider=apple&linkStatus=error&error=Link+cancelled")) { error in
            XCTAssertEqual(error.localizedDescription, "Link cancelled")
        }
    }

    func testProtectedReauthenticationOnlyReplacesCredentialsForTheCurrentAccount() throws {
        let store = CredentialFixture()
        let state = store.state()
        func grant(subject: String?, refresh: String) throws -> TokenResponse {
            let claims: [String: String] = subject.map { ["sub": $0] } ?? [:]
            let payload = try JSONEncoder().encode(claims).base64EncodedString()
            return TokenResponse(accessToken: "e30." + payload + ".", refreshToken: refresh, expiresIn: 300)
        }
        let original = try grant(subject: "first", refresh: "original")
        try state.commitSignIn(original, attempt: state.beginSignIn())
        let snapshot = state.snapshot()
        let other = try grant(subject: "second", refresh: "other")
        let missing = try grant(subject: nil, refresh: "missing")
        for (response, expected) in [(other, "first"), (other, "second"), (missing, "first")] {
            XCTAssertThrowsError(try state.commitSignIn(response, attempt: state.beginSignIn(), requiringAccount: expected)) {
                guard case NetworkError.reauthenticationAccountMismatch = $0 else { return XCTFail("Expected account mismatch") }
            }
            XCTAssertTrue(state.isCurrent(snapshot))
            XCTAssertEqual(state.snapshot().refreshToken, original.refreshToken)
            XCTAssertEqual(state.snapshot().accessToken, original.accessToken)
        }
        let verified = try grant(subject: "first", refresh: "verified")
        try state.commitSignIn(verified, attempt: state.beginSignIn(), requiringAccount: "first")
        XCTAssertEqual(state.snapshot().refreshToken, "verified")
    }

    func testAccountAccessReturnRequiresTheInitiatingTransactionAndExactPath() throws {
        let base = ServerProfile.accountReturn
        let state = String(repeating: "a", count: 43)
        let url = try XCTUnwrap(URL(string: base + "?client_state=\(state)"))
        let target = try AppleWebReturn(url, accountAccess: true)
        for response in [
            base + "?client_state=second",
            base + "?client_state=\(state)&client_state=second",
            base + "/?client_state=\(state)",
            ServerProfile.loginReturn + "?client_state=\(state)"
        ] {
            XCTAssertFalse(target.matches(try XCTUnwrap(URL(string: response))))
        }
        XCTAssertTrue(target.matches(try XCTUnwrap(URL(string: base + "?client_state=\(state)&linkStatus=success"))))
        XCTAssertThrowsError(try AppleWebReturn(URL(string: "https://other.example/account-access/native/ios/callback?client_state=\(state)")!, accountAccess: true))
        XCTAssertThrowsError(try AppleWebReturn(URL(string: base + "?client_state=short")!, accountAccess: true))
    }

    func testServerDisplayKeepsTheHostAndPortAndDistinguishesAccountServers() throws {
        let website = try XCTUnwrap(URL(string: "https://gaia.example.test:443/team"))
        let shared = try XCTUnwrap(URL(string: "https://GAIA.example.test"))
        let otherPort = try XCTUnwrap(URL(string: "https://gaia.example.test:8443"))
        let otherHost = try XCTUnwrap(URL(string: "https://accounts.example.test"))
        for (issuer, expected) in [(shared, true), (otherPort, false), (otherHost, false)] {
            let profile = ServerProfile(issuer: issuer, frontend: website, api: issuer.appending(path: "api"))
            XCTAssertEqual(profile.websiteHandlesSignIn, expected)
            XCTAssertEqual(profile.websiteDisplayAddress, "gaia.example.test:443")
        }

        let pasted = try XCTUnwrap(URL(string: "HTTPS://gaia.example.test:8443/team"))
        XCTAssertEqual(ServerProfile.httpsOrigin(pasted)?.absoluteString, "https://gaia.example.test:8443")
        XCTAssertTrue(ServerProfile(issuer: otherPort, frontend: pasted, api: otherPort).websiteHandlesSignIn)

        let ipv6 = try XCTUnwrap(URL(string: "https://[::1]:8443/gaia"))
        XCTAssertEqual(ServerProfile(issuer: otherHost, frontend: ipv6, api: otherHost).websiteDisplayAddress, "[::1]:8443")
    }

    func testProfileBindsNetworkRequestsToTheConfirmedAPIOrigin() throws {
        let issuer = try XCTUnwrap(URL(string: "https://api.example.test:8443"))
        let frontend = try XCTUnwrap(URL(string: "https://chat.example.test"))
        let profile = ServerProfile(issuer: issuer, frontend: frontend, api: issuer.appending(path: "service/v2"))
        XCTAssertTrue(profile.ownsRequest(try XCTUnwrap(URL(string: "wss://api.example.test:8443/ws?q=1"))))
        XCTAssertFalse(profile.ownsRequest(frontend))
        XCTAssertFalse(profile.ownsRequest(try XCTUnwrap(URL(string: "https://api.example.test/service/v2"))))
    }

    func testLateRefreshCannotRestoreLogoutOrOverwriteNewLogin() throws {
        let store = CredentialFixture(); let state = store.state()
        try state.commitSignIn(store.token("old"), attempt: state.beginSignIn())
        let old = state.snapshot()
        state.clear()
        XCTAssertThrowsError(try state.commitRefresh(store.token("late"), expected: old))
        XCTAssertNil(state.snapshot().accessToken)
        try state.commitSignIn(store.token("new"), attempt: state.beginSignIn())
        XCTAssertThrowsError(try state.commitRefresh(store.token("late"), expected: old))
        XCTAssertEqual(state.snapshot().accessToken, "new-access")
        XCTAssertFalse(state.clear(expected: old))
    }
    func testConcurrentRefreshResultsCommitOneCredentialPair() throws {
        let store = CredentialFixture(); let state = store.state()
        try state.commitSignIn(store.token("old"), attempt: state.beginSignIn())
        let first = state.snapshot(); let second = state.snapshot()
        XCTAssertEqual(try state.commitRefresh(store.token("one"), expected: first), "one-access")
        XCTAssertEqual(try state.commitRefresh(store.token("two"), expected: second), "one-access")
        XCTAssertEqual(state.snapshot().refreshToken, "one-refresh")
    }
    func testCancelledSignInCannotCommit() throws {
        let store = CredentialFixture(); let state = store.state(); let attempt = state.beginSignIn()
        state.cancelSignIn()
        XCTAssertThrowsError(try state.commitSignIn(store.token("late"), attempt: attempt))
        XCTAssertNil(state.snapshot().refreshToken)
    }
    func testPersistenceFailureClearsAuthorityBeforeNotifying() throws {
        let store = CredentialFixture(); let state = store.state()
        try state.commitSignIn(store.token("old"), attempt: state.beginSignIn())
        let old = state.snapshot(); store.failWrites = true
        XCTAssertThrowsError(try state.commitRefresh(store.token("bad"), expected: old))
        XCTAssertFalse(state.isCurrent(old)); XCTAssertNil(state.snapshot().accessToken)
        XCTAssertNil(state.snapshot().refreshToken)
    }
    func testSnapshotDescriptionDoesNotExposeCredentials() throws {
        let store = CredentialFixture(); let state = store.state()
        try state.commitSignIn(store.token("secret"), attempt: state.beginSignIn())
        XCTAssertFalse(String(describing: state.snapshot()).contains("secret"))
    }
}
private final class CredentialFixture {
    var values: [String: String] = [:]; var failWrites = false
    func state() -> OAuthCredentialState {
        OAuthCredentialState(read: { self.values[$0] }, write: { key, value in
            if self.failWrites { return false }; self.values[key] = value; return true
        }, remove: { self.values.removeValue(forKey: $0) })
    }
    func token(_ id: String) -> TokenResponse { TokenResponse(accessToken: id + "-access", refreshToken: id + "-refresh", expiresIn: 300) }
}
