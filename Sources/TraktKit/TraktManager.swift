//
//  TraktManager.swift
//  TraktKit
//
//  Created by Maximilian Litteral on 2/4/15.
//  Copyright (c) 2015 Maximilian Litteral. All rights reserved.
//

import Foundation
import SwiftAPIClient
import os

public extension Notification.Name {
    static let TraktAccountStatusDidChange = Notification.Name(rawValue: "signedInToTrakt")
}

/// Wrapper class to allow TraktManager to reference itself as a TokenRefreshHandler
private final class TraktTokenRefreshWrapper: TokenRefreshHandler, @unchecked Sendable {
    weak var manager: TraktManager?
    
    func refreshToken(using refreshToken: String, client: APIClient) async throws -> AuthenticationState {
        guard let manager else {
            throw TraktManager.TraktClientError.userNotAuthorized
        }
        return try await manager.refreshToken(using: refreshToken, client: client)
    }
}

public final class TraktManager: APIClient, @unchecked Sendable {

    // MARK: - Types

    /// Errors related to the operation of TraktKit client.
    public enum TraktClientError: Error {
        case missingClientInfo
        case malformedURL
        case userNotAuthorized
        case couldNotParseData
        case invalidRefreshToken
    }

    /// Possible errors thrown when polling for an access code.
    public enum TraktTokenError: Error {
        // 404
        case invalidDeviceCode
        // 409
        case alreadyUsed
        // 410
        case expired
        // 418
        case denied
        // 429
        case tooManyRequests
        case unexpectedStatusCode
        case missingAccessCode
    }

    // MARK: - Properties

    static let logger = Logger(subsystem: "TraktKit", category: "TraktManager")

    // MARK: Internal
    internal let clientId: String
    internal let clientSecret: String
    internal let redirectURI: String

    private let tokenRefreshWrapper: TraktTokenRefreshWrapper

    internal static let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    // MARK: Public

    /// The hosts this manager's requests go to.
    public let environment: TraktEnvironment

    public var oauthURL: URL? {
        authorizationURL(adding: [])
    }
    
    /// Generates an OAuth URL with PKCE (Proof Key for Code Exchange) support
    /// - Parameter codeChallenge: The code challenge generated from the code verifier
    /// - Returns: The authorization URL to present to the user
    public func oauthURL(codeChallenge: String) -> URL? {
        authorizationURL(adding: [
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ])
    }

    private func authorizationURL(adding queryItems: [URLQueryItem]) -> URL? {
        var urlComponents = URLComponents(url: environment.authURL.appendingPathComponent("oauth/authorize"), resolvingAgainstBaseURL: false)
        urlComponents?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
        ] + queryItems
        return urlComponents?.url
    }

    // MARK: - Lifecycle

    /**
     Initializes the TraktManager.

     > important: Call `refreshCurrentAuthState` shortly after initializing `TraktManager`, otherwise authenticated calls will fail.

     - Parameters:
       - session: URLSession to use for network requests. Pass a dedicated `URLSession`
         here when constructing a sibling `TraktManager` that should run on isolated
         network resources (e.g., to keep sync requests from contending with user-facing
         requests for HTTP connections).
       - environment: The hosts to send requests to. Defaults to `.production`.
       - clientId: Your Trakt API client ID
       - clientSecret: Your Trakt API client secret (optional when using PKCE)
       - redirectURI: Your OAuth redirect URI
       - userAgent: We suggest using your app and version like `MyAppName/1.0.0`
       - authStorage: Storage used to construct a default `AuthCoordinator` when
         `sharedAuthCoordinator` is not provided. Ignored otherwise.
       - sharedAuthCoordinator: An existing `AuthCoordinator` to share auth state with.
         When provided, this manager will read/write tokens through the same coordinator
         as the manager that originally created it, and refresh attempts are coalesced
         across all sharing managers. Use this to construct a sibling manager whose
         only difference is the underlying `URLSession`.
       - errorHandler: Decides whether each failed request is retried, fails, or stops a
         paged fetch. Defaults to `APIClient.defaultErrorHandler()`, which sends a
         rate-limited request up to 3 times; pass `APIClient.defaultErrorHandler(retryLimit:)`
         for another limit. A route can replace it with `errorHandler(_:)`.
     */
    public init(
        session: URLSession = URLSession(configuration: .default),
        environment: TraktEnvironment = .production,
        clientId: String,
        clientSecret: String = "",
        redirectURI: String,
        userAgent: String,
        authStorage: any TraktAuthentication = KeychainTraktAuthentication(),
        sharedAuthCoordinator: AuthCoordinator? = nil,
        errorHandler: @escaping @Sendable (RequestFailure) -> FailureResponse = APIClient.defaultErrorHandler()
    ) {
        self.environment = environment
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.redirectURI = redirectURI
        self.tokenRefreshWrapper = TraktTokenRefreshWrapper()

        let config = APIClient.Configuration(
            baseURL: environment.apiURL,
            additionalHeaders: [
                "trakt-api-version": "2",
                "trakt-api-key": clientId,
                "User-Agent": userAgent
            ],
            // Trakt's pagination header names match SwiftAPIClient's defaults.
            paginationHeaders: .default,
            responseHandler: TraktResponseHandler(),
            errorHandler: errorHandler
        )

        let coordinator = sharedAuthCoordinator ?? AuthCoordinator(
            storage: authStorage,
            refreshHandler: tokenRefreshWrapper,
            refreshThreshold: 3600 // Refresh 1 hour before expiration (Trakt tokens last 7 days)
        )

        super.init(configuration: config, session: session, authCoordinator: coordinator)

        // Set the wrapper's reference to self after super.init.
        // When `sharedAuthCoordinator` is provided, the coordinator's existing handler
        // (bound to the original manager) drives refreshes; this wrapper is unused but
        // harmless.
        tokenRefreshWrapper.manager = self
    }

    /// Initialize TraktManager and refreshes the auth state
    /// - Parameters:
    ///   - session: URLSession to use for network requests
    ///   - environment: The hosts to send requests to. Defaults to `.production`.
    ///   - clientId: Your Trakt API client ID
    ///   - clientSecret: Your Trakt API client secret (optional when using PKCE)
    ///   - redirectURI: Your OAuth redirect URI
    ///   - authStorage: Storage used to construct a default `AuthCoordinator`
    ///     when `sharedAuthCoordinator` is not provided. Ignored otherwise.
    ///   - sharedAuthCoordinator: An existing `AuthCoordinator` to share auth state with.
    ///     See the synchronous initializer for details.
    ///   - errorHandler: Decides whether each failed request is retried, fails, or stops a
    ///     paged fetch. Defaults to `APIClient.defaultErrorHandler()`. See the synchronous
    ///     initializer for details.
    public init(
        session: URLSession = URLSession(configuration: .default),
        environment: TraktEnvironment = .production,
        clientId: String,
        clientSecret: String = "",
        redirectURI: String,
        userAgent: String,
        authStorage: any TraktAuthentication = KeychainTraktAuthentication(),
        sharedAuthCoordinator: AuthCoordinator? = nil,
        errorHandler: @escaping @Sendable (RequestFailure) -> FailureResponse = APIClient.defaultErrorHandler()
    ) async {
        self.environment = environment
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.redirectURI = redirectURI
        self.tokenRefreshWrapper = TraktTokenRefreshWrapper()

        let config = APIClient.Configuration(
            baseURL: environment.apiURL,
            additionalHeaders: [
                "trakt-api-version": "2",
                "trakt-api-key": clientId,
                "User-Agent": userAgent
            ],
            // Trakt's pagination header names match SwiftAPIClient's defaults.
            paginationHeaders: .default,
            responseHandler: TraktResponseHandler(),
            errorHandler: errorHandler
        )

        let coordinator = sharedAuthCoordinator ?? AuthCoordinator(
            storage: authStorage,
            refreshHandler: tokenRefreshWrapper,
            refreshThreshold: 3600
        )

        super.init(configuration: config, session: session, authCoordinator: coordinator)

        tokenRefreshWrapper.manager = self

        _ = try? await refreshCurrentAuthState()
    }

    // MARK: - Authentication

    public func getToken(authorizationCode code: String) async throws -> AuthenticationInfo {
        let authenticationInfo = try await auth().getAccessToken(for: code).perform()
        await saveCredentials(for: authenticationInfo, postAccountStatusChange: true)
        return authenticationInfo
    }
    
    /// Exchange authorization code for access token using PKCE (Proof Key for Code Exchange)
    /// - Parameters:
    ///   - code: The authorization code received from the redirect URI
    ///   - codeVerifier: The code verifier that was used to generate the code challenge
    /// - Returns: Authentication information including access and refresh tokens
    public func getToken(authorizationCode code: String, codeVerifier: String) async throws -> AuthenticationInfo {
        let authenticationInfo = try await auth().getAccessToken(for: code, codeVerifier: codeVerifier).perform()
        await saveCredentials(for: authenticationInfo, postAccountStatusChange: true)
        return authenticationInfo
    }

    // MARK: - Authentication - Devices

    /**
     Generate new codes to start the device authentication process. The `device_code` and interval will be used later to poll for the `access_token`. The `user_code` and `verification_url` should be presented to the user as mentioned in the flow steps above.

     **QR Code**

     You might consider generating a QR code for the user to easily scan on their mobile device. The QR code should be a URL that redirects to the `verification_url` and appends the `user_code`. For example, `https://trakt.tv/activate/5055CC52` would load the Trakt hosted `verification_url` and pre-fill in the `user_code`.
     */
    public func getAppCode() async throws -> DeviceCode {
        try await auth().generateDeviceCode().perform()
    }

    public func pollForAccessToken(deviceCode: DeviceCode) async throws {
        let startTime = Date()

        while true {
            let (tokenResponse, statusCode) = try await auth().requestAccessToken(code: deviceCode.deviceCode)

            switch statusCode {
            case 200:
                if let tokenResponse {
                    await saveCredentials(for: tokenResponse, postAccountStatusChange: true)
                    return
                }
                throw TraktTokenError.missingAccessCode

            case 400:
                // Pending - continue polling
                break
            case 404: throw TraktTokenError.invalidDeviceCode
            case 409: throw TraktTokenError.alreadyUsed
            case 410: throw TraktTokenError.expired
            case 418: throw TraktTokenError.denied
            case 429:
                // Too many requests - wait before polling again
                try await Task.sleep(for: .seconds(10))
                continue
            default:
                throw TraktTokenError.unexpectedStatusCode
            }

            // Stop polling if `expires_in` time has elapsed
            if Date().timeIntervalSince(startTime) >= deviceCode.expiresIn {
                throw TraktTokenError.expired
            }

            try await Task.sleep(for: .seconds(deviceCode.interval))
        }
    }

    // TODO: Find replacement for posting `TraktAccountStatusDidChange` to alert apps of account change.
    private func saveCredentials(for authInfo: AuthenticationInfo, postAccountStatusChange: Bool = false) async {
        let expiresDate = Date(timeIntervalSince1970: authInfo.createdAt).addingTimeInterval(authInfo.expiresIn)

        let authenticationState = AuthenticationState(
            accessToken: authInfo.accessToken,
            refreshToken: authInfo.refreshToken,
            expirationDate: expiresDate
        )
        await authCoordinator?.storage.updateState(authenticationState)
        updateCachedAuthState(authenticationState)

        // Post notification
        if postAccountStatusChange {
            await MainActor.run {
                NotificationCenter.default.post(name: .TraktAccountStatusDidChange, object: nil)
            }
        }
    }

    // MARK: Refresh access token

    /// Ensures the access token is valid before making authenticated requests,
    /// refreshing via the `AuthCoordinator` if it has expired. The coordinator
    /// coalesces concurrent refreshes into one, avoiding reuse of Trakt's now
    /// single-use refresh tokens.
    ///
    /// Call this only for authenticated flows: it throws
    /// ``TraktClientError/userNotAuthorized`` when no credentials are stored
    /// (the user has never signed in or has signed out) and
    /// ``TraktClientError/missingClientInfo`` when the client is misconfigured.
    /// Non-authenticated requests work without calling this.
    public func refreshTokenIfNeeded() async throws {
        let state: AuthenticationState?
        do throws(AuthenticationError) {
            state = try await refreshCurrentAuthState()
        } catch .notConfigured {
            throw TraktClientError.missingClientInfo
        }

        // A nil state means the user has never authenticated (or signed out).
        guard let state else {
            throw TraktClientError.userNotAuthorized
        }

        // A non-expired state is good to go; only refresh when the token is past
        // its expiration date.
        guard state.isExpired else { return }
        guard let authCoordinator else { throw TraktClientError.missingClientInfo }
        do {
            try await authCoordinator.performTokenRefresh(client: self)
        } catch let error as TraktClientError {
            throw error
        } catch APIError.unauthorized {
            throw TraktClientError.userNotAuthorized
        }
    }
}
// MARK: - TokenRefreshHandler

extension TraktManager: TokenRefreshHandler {
    /// Refreshes the access token using Trakt's OAuth refresh token endpoint
    /// - Parameters:
    ///   - refreshToken: The refresh token to use for obtaining a new access token
    ///   - client: The APIClient instance (not used since we use our own auth() routes)
    /// - Returns: A new AuthenticationState with updated tokens and expiration date
    public func refreshToken(using refreshToken: String, client: APIClient) async throws -> AuthenticationState {
        do {
            let authInfo = try await auth().getAccessToken(from: refreshToken).perform()
            
            let expiresDate = Date(timeIntervalSince1970: authInfo.createdAt)
                .addingTimeInterval(authInfo.expiresIn)
            
            return AuthenticationState(
                accessToken: authInfo.accessToken,
                refreshToken: authInfo.refreshToken,
                expirationDate: expiresDate
            )
        } catch TraktError.unauthorized, TraktError.badRequest, TraktError.serverError {
            // Trakt reports a rejected grant as 400 `invalid_grant`; 401 is kept in
            // case it is still sent. Some stale sessions instead fail with an
            // undocumented 5xx on every attempt, leaving re-authentication as the only
            // way out. Cloudflare's 520–522 are `TraktAPIError`s and pass through as
            // outages. Only the token endpoint reaches this catch.
            throw TraktClientError.invalidRefreshToken
        }
    }
}

