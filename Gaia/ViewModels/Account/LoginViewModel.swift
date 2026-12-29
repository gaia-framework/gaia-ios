import GaiaSDK
import AuthenticationServices
import Foundation

@MainActor
final class LoginViewModel: ObservableObject {
    @Published var errorMessage: String?
    @Published var showAlert = false
    @Published private(set) var sessionRestoreFailed = false
    @Published private(set) var isBrowserSignInInProgress = false

    @Published private(set) var selectedServer = ServerProfile.current
    private(set) var authService: AuthService

    func selectServer(_ profile: ServerProfile) throws {
        guard !isBrowserSignInInProgress, services == nil,
              KeychainHelper.getFromKeychain(key: "REFRESH_TOKEN") == nil else { throw NetworkError.invalidResponse }
        invalidateSessionChecks()
        OAuthCredentialState.shared.clear()
        try storeSelectedServer(profile)
    }

    private func storeSelectedServer(_ profile: ServerProfile) throws {
        // A synchronous defaults notification must see this as our own update.
        let previous = selectedServer
        selectedServer = profile
        do {
            try profile.save()
        } catch {
            selectedServer = previous
            throw error
        }
        authService = AuthService(baseURL: profile.baseURL, apiVersion: profile.api.lastPathComponent, apiKey: "")
    }

    func synchronizeServer() {
        guard ServerProfile.isSelectable, let profile = ServerProfile.current, selectedServer != profile else { return }
        invalidateSessionChecks()
        services = nil
        selectedServer = profile
        authService = AuthService(baseURL: profile.baseURL, apiVersion: profile.api.lastPathComponent, apiKey: "")
        appRouter.navigateToLogin()
    }

    @Published private(set) var services: ServiceBundle?

    let appRouter: AppRouter
    private var bootstrapped = false
    private var sessionGeneration = UUID()
    private var browserSignInTask: Task<Void, Never>?
    private var refreshTimer: Timer?
    private var isSessionCheckInFlight = false

    init(appRouter: AppRouter) {
        let apiBaseURL = AppConfig.baseURL
        let apiVersion = AppConfig.apiVersion
        self.authService = AuthService(baseURL: apiBaseURL, apiVersion: apiVersion, apiKey: "")
        self.appRouter = appRouter
    }

    func signInWithBrowser(from presentationAnchor: ASPresentationAnchor?) {
        guard !isBrowserSignInInProgress, !ServerProfile.isSelectable || selectedServer != nil else {
            return
        }

        guard let presentationAnchor else {
            errorMessage = "Sign-in is still initializing. Please try again."
            showAlert = true
            return
        }

        let generation = sessionGeneration
        isBrowserSignInInProgress = true
        browserSignInTask = Task { [weak self] in
            guard let self else { return }
            guard generation == sessionGeneration else { return }
            defer {
                if generation == sessionGeneration {
                    isBrowserSignInInProgress = false
                    browserSignInTask = nil
                }
            }

            do {
                guard let saved = selectedServer else { return }
                let updated = try await saved.refreshedAPIMount()
                try Task.checkCancellation()
                guard generation == sessionGeneration, ServerProfile.current == saved else { return }
                if updated != saved { try storeSelectedServer(updated) }
                let response = try await authService.signInWithBrowser(presentationAnchor: presentationAnchor)
                guard generation == sessionGeneration else { return }
                services = try ServiceHelper.setupServices()
                startTokenRefreshTimer()
                await finishSignIn(accessToken: response.accessToken)
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                return
            } catch OAuthCredentialState.Failure.obsolete {
                return
            } catch let error as NetworkError {
                guard generation == sessionGeneration, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                showAlert = true
            } catch {
                guard generation == sessionGeneration, !Task.isCancelled else { return }
                errorMessage = (error as? ServerProfile.DiscoveryError)?.errorDescription ?? "GAIA sign-in could not be completed. Please try again."
                showAlert = true
            }
        }
    }

    func cancelBrowserSignIn() {
        browserSignInTask?.cancel()
        authService.cancelBrowserSignIn()
    }

    func bootstrapSessionIfNeeded() {
        guard !bootstrapped else { return }
        bootstrapped = true
        checkAndRefreshToken()
    }

    func checkAndRefreshToken() {
        if ServerProfile.isSelectable && selectedServer == nil {
            appRouter.navigateToLogin()
            return
        }
        guard !isSessionCheckInFlight else { return }
        isSessionCheckInFlight = true
        let generation = sessionGeneration
        sessionRestoreFailed = false

        Task { [weak self] in
            guard let self else { return }
            defer { if generation == sessionGeneration { isSessionCheckInFlight = false } }
            guard generation == sessionGeneration else { return }

            guard KeychainHelper.getFromKeychain(key: "REFRESH_TOKEN") != nil else {
                showLoginAfterSessionEnded()
                return
            }

            do {
                let accessToken = try await restoreAccessToken(generation: generation)
                guard generation == sessionGeneration else { return }
                if services == nil { services = try ServiceHelper.setupServices() }
                startTokenRefreshTimer()
                await finishSignIn(accessToken: accessToken)
            } catch {
                guard generation == sessionGeneration else { return }
                if error is OAuthRefreshError, OAuthCredentialState.shared.snapshot().accessToken == nil {
                    showLoginAfterSessionEnded()
                } else if services == nil {
                    sessionRestoreFailed = true
                }
            }
        }
    }

    func refreshTokenIfNeeded() async {
        guard KeychainHelper.getFromKeychain(key: "REFRESH_TOKEN") != nil else {
            if services != nil { showLoginAfterSessionEnded() }
            return
        }
        let generation = sessionGeneration
        do {
            _ = try await validAccessToken()
        } catch {
            guard generation == sessionGeneration else { return }
            if error is OAuthRefreshError, OAuthCredentialState.shared.snapshot().accessToken == nil {
                showLoginAfterSessionEnded()
            }
        }
    }

    func disconnectForServerChange() {
        let previous = authService
        invalidateSessionChecks()
        let token = try? previous.endLocalSession()
        services = nil
        sessionRestoreFailed = false
        appRouter.navigateToLogin()
        if let token {
            Task { try? await previous.revokeRefreshToken(token) }
        }
    }

    func logout() async {
        invalidateSessionChecks()
        let generation = sessionGeneration
        do { try await authService.logoutAsync() }
        catch {
            guard generation == sessionGeneration else { return }
            errorMessage = "Signed out on this device. Server revocation could not be confirmed."
            showAlert = true
        }
        guard generation == sessionGeneration else { return }
        services = nil
        appRouter.navigateToLogin()
    }

    private func restoreAccessToken(generation: UUID) async throws -> String {
        let authority = OAuthCredentialState.shared.snapshot().authority
        do {
            return try await validAccessToken()
        } catch NetworkError.httpError(let status, _) where status == 404 || status == 410 {
            guard services == nil, let saved = selectedServer, saved == ServerProfile.current else {
                throw NetworkError.httpError(statusCode: status, message: nil)
            }
            let updated = try await saved.refreshedAPIMount()
            guard updated != saved else { throw NetworkError.httpError(statusCode: status, message: nil) }
            guard generation == sessionGeneration, ServerProfile.current == saved,
                  OAuthCredentialState.shared.snapshot().authority == authority else {
                throw OAuthCredentialState.Failure.obsolete
            }
            try storeSelectedServer(updated)
            return try await authService.refreshTokenAsync()
        }
    }

    private func validAccessToken() async throws -> String {
        let expiry = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN_EXPIRY")
            .flatMap { ISO8601DateFormatter().date(from: $0) }
        if let accessToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN"),
           let expiry,
           expiry.timeIntervalSinceNow > 300 {
            return accessToken
        }
        return try await authService.refreshTokenAsync()
    }

    private func finishSignIn(accessToken _: String) async {
        appRouter.navigateToHome()
        appRouter.consumePendingShortcutAction()
    }

    private func showLoginAfterSessionEnded() {
        if services != nil {
            invalidateSessionChecks()
            services = nil
        }
        sessionRestoreFailed = false
        appRouter.navigateToLogin()
    }

    private func startTokenRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { await self?.refreshTokenIfNeeded() }
        }
    }

    private func invalidateSessionChecks() {
        browserSignInTask?.cancel()
        browserSignInTask = nil
        authService.cancelBrowserFlowsForServer()
        isBrowserSignInInProgress = false
        sessionGeneration = UUID()
        isSessionCheckInFlight = false
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

}
