# Contributing to GAIA for iOS

## Make a change

1. Start a feature or documentation branch from the current `develop`. External contributors can push that branch to their own fork and open a pull request against `gaia-framework/gaia-ios:develop`.
2. Follow [Run the app](README.md#run-the-app) for simulator setup. For a device build, use the ignored local signing configuration described in [Deployment Configuration](README.md#deployment-configuration).
3. Put reusable API models and transport changes in [GaiaSDK](Sources/GaiaSDK). Keep SwiftUI, device permissions, and app session management in [Gaia](Gaia). If a change affects a backend contract, identify the compatible server version or capability in the PR.
4. Run the relevant [local checks](README.md#test-your-changes). For SDK changes, run the package tests and standalone consumer check. For app changes, use the Xcode validation script. For UI changes, describe which device layouts you checked. Use disposable accounts for live tests and remove private server addresses, account details, and credentials from shared logs and screenshots.
5. Open a PR describing the behavior change and what you tested. Update the relevant [developer guide](docs/README.md) when setup or usage changes.

Feature and documentation PRs target `develop`, where changes are integrated and tested. Stable releases land on `main`.

## Choose which version to change

| Component | Source | When to change it |
| --- | --- | --- |
| Apple app and widget | [AppVersion.xcconfig](Gaia/Configs/AppVersion.xcconfig) | Maintainers set `MARKETING_VERSION` for an app version and advance `CURRENT_PROJECT_VERSION` for the next distributed build. |
| Swift SDK | [SDK_VERSION](SDK_VERSION) | Choose the next plain SemVer when releasing changes to either package product under [Sources](Sources) (`GaiaSDK` or `GaiaCodeReview`) or `Package.swift` after a stable SDK tag. An app-only change can keep the existing SDK version. |
| Overall GAIA Apple release | [GitVersion configuration](GitVersion.yml) | Maintainers choose the release or hotfix branch version. GitVersion calculates the version and the workflow checks it against the branch name. |

## Cut a release

1. In the organization repository, branch `release/X.Y.Z` from the tested `develop` revision you want to ship. For an urgent patch to the shipped version, branch `hotfix/X.Y.Z` from `main`. Make any release-specific fixes and version updates on that branch.
2. Check the app version/build and SDK version, then push the branch. The [release workflow](.github/workflows/apple-release.yml) rehearses release planning. When an SDK candidate is due, it tests the package and external consumer and publishes a tag such as `0.8.0-rc.7`.
3. Open a PR from that same repository branch into `main`. Let the release and Xcode checks finish. Use **Create a merge commit** so the planner can verify the reviewed branch as the second parent. Squash and rebase merges do not preserve that parent. Leave CI enabled for release commits and merges.
4. After the merge, check the release workflow and GitHub Releases. The workflow creates the overall `apple-vX.Y.Z` tag and GitHub Release, records the app version/build and SDK version, and creates the plain SwiftPM tag when due. The first release needs no existing tags. A later app-only release reuses the stable SDK tag.
5. After publication, the workflow opens or reuses a PR from a branch named `automation/sync-main-to-develop-<short-sha>` into `develop` at the shipped commit. A maintainer selects **Approve workflows to run** on the PR if GitHub prompts. Auto-merge uses a merge commit once the required iOS check passes. Resolve any conflicts on the sync branch and enable auto-merge if needed. Rerunning the release workflow skips the sync when `develop` already contains the release.
6. If distributing a signed app, archive and distribute it separately with Xcode. The GitHub workflow publishes Git tags and release notes. It does not upload a binary to TestFlight or the App Store.

See [SDK versions and publishing](docs/swift-sdk.md#versions-and-publishing) for the package consumer’s view.
