#!/usr/bin/env bash
# Resolve a tagged, standalone copy of the package exactly as an external client would.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
version=$(cat SDK_VERSION)
package="$scratch/gaia-ios"
mkdir -p "$package" "$scratch/Consumer/Sources"
cp -R Package.swift Sources Tests "$package"
git -C "$package" init -q
git -C "$package" add .
git -C "$package" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm "SDK fixture"
git -C "$package" tag "$version"

cd "$scratch/Consumer"
cat > Package.swift <<MANIFEST
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Consumer",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "file://$package", exact: "$version")],
    targets: [.executableTarget(name: "Consumer", dependencies: [
        .product(name: "GaiaSDK", package: "gaia-ios"),
        .product(name: "GaiaCodeReview", package: "gaia-ios")
    ], path: "Sources")]
)
MANIFEST
cat > Sources/main.swift <<'SWIFT'
import Foundation
import GaiaSDK
import GaiaCodeReview

// Swift 6 checks that a main-actor UI can call the SDK and receive its results.
@MainActor final class ProjectScreen {
    let client: GaiaClient
    init(client: GaiaClient) { self.client = client }
    func load() async throws -> [GaiaProject] { try await client.projects.list() }
}

final class ProjectsFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        precondition(["/api/projects", "/api/code/sessions"].contains(url.path))
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let payload = url.path == "/api/projects" ? "[]" : #"{"sessions":[]}"#
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

let configuration = URLSessionConfiguration.ephemeral
configuration.protocolClasses = [ProjectsFixture.self]
let api = GaiaClient(endpoint: URL(string: "https://example.invalid/api")!,
                     session: URLSession(configuration: configuration)) { _ in "fixture" }
let (data, _) = try await api.perform(.listProjects)
let contractProjects = try api.decode([GaiaProject].self, from: data)
precondition(contractProjects.isEmpty)
let projects = try await ProjectScreen(client: api).load()
precondition(projects.isEmpty)
let sessions = try await api.codeSessions.list()
precondition(sessions.isEmpty)
precondition(CodeModelName.shortName("provider/example") == "example")
let item = RunContentItem(type: "text", text: "Hello")
precondition(tryResult(api, item) == "Hello")
func tryResult(_ client: GaiaClient, _ item: RunContentItem) -> String? {
    try? client.decode(RunContentItem.self, from: client.encode(item)).text
}
SWIFT
swift run Consumer
