import Foundation
@testable import GaiaSDK
import XCTest

final class DiscoveryTests: XCTestCase {
    let website = URL(string: "https://chat.example")!
    let issuer = URL(string: "https://api.example")!

    func testSeparateIssuerIsVerifiedBeforeReturningTheProfile() async throws {
        let profile = GaiaServer(issuer: issuer, frontend: website, api: issuer.appending(path: "api"))
        var requests: [URL] = []
        let result = try await GaiaServer.resolve(website.absoluteString, verifySeparateIssuer: true) { url in
            requests.append(url)
            return profile
        }
        XCTAssertEqual(result, profile)
        XCTAssertEqual(requests, [website, issuer])
        do {
            _ = try await GaiaServer.resolve(website.absoluteString, verifySeparateIssuer: true) { url in
                url == self.website ? profile : GaiaServer(issuer: self.issuer, frontend: self.issuer, api: self.issuer)
            }
            XCTFail("Expected disagreement between the website and issuer to fail")
        } catch GaiaServer.DiscoveryError.mismatch { /* This test expects the operation to fail. */ }
    }

    func testPreviewAndSingleOriginDiscoveryFetchOnlyOnce() async throws {
        for verify in [false, true] {
            let profile = GaiaServer(issuer: verify ? website : issuer, frontend: website, api: verify ? website : issuer)
            var requests: [URL] = []
            _ = try await GaiaServer.resolve(website.absoluteString, verifySeparateIssuer: verify) { url in
                requests.append(url)
                return profile
            }
            XCTAssertEqual(requests, [website])
        }
    }
}
