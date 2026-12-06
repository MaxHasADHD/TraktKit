# Changelog

All notable changes to TraktKit will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [3.14.0]

### Added
- **`errorHandler`, passed to `TraktManager(…errorHandler:)`**, decides what happens to every failed
  request the manager sends: retry it after a delay (`.retry(after:)`), throw its error (`.fail`),
  or throw and stop a paged fetch (`.stop`). It receives SwiftAPIClient's `RequestFailure`, with the
  request, the response, its body, the error and the attempt number. The error is the one
  `TraktResponseHandler` threw, or the `URLSession` error when no response arrived, in which case
  the response and body are `nil`.
  It defaults to `APIClient.defaultErrorHandler()`, so a manager created without one behaves as
  before. Set it once here rather than on each request; a single route can still replace it with
  `errorHandler(_:)`. To change only the retry limit, pass
  `APIClient.defaultErrorHandler(retryLimit:)`.

### Changed
- Requires SwiftAPIClient 1.9.0, for error handlers. Its `retryLimit:` parameters on `perform`,
  `fetchData`, `fetchAllPages`, `pagedResults` and `EmptyRoute.perform` are deprecated: set the limit
  with `TraktManager(…errorHandler: APIClient.defaultErrorHandler(retryLimit:))`, or on one route
  with `.errorHandler(APIClient.defaultErrorHandler(retryLimit:))`.
- A rate-limited request now waits exactly as long as Trakt's `Retry-After` header says before it is
  sent again; SwiftAPIClient 1.9.0 no longer adds a random 0–30 seconds to the wait.

## [3.13.0] - 2026-10-22

### Changed
- **Sign-in moves to `auth.trakt.tv`.** Trakt now serves every OAuth request from `auth.trakt.tv`:
  the sign-in page, exchanging and refreshing tokens, revoking a token, and device authentication.
  It starts enforcing this on February 1, 2027, after which apps still signing in through `trakt.tv`
  or `api.trakt.tv` may fail to sign users in
  ([announcement](https://github.com/trakt/trakt-api/discussions/1031)). `oauthURL`,
  `oauthURL(codeChallenge:)` and every request in `AuthenticationResource`, including the token
  refresh `AuthCoordinator` runs, now use it. Every other request stays on `api.trakt.tv`.
- Requires SwiftAPIClient 1.8.0, for requests to a second host.

### Added
- **`TraktEnvironment`**, passed to `TraktManager(environment:…)`, says where requests go: an API URL
  and an auth URL. Use `.production` (the default), or `.premium` (`apiz.trakt.tv`) for apps on
  Trakt's Developer Premium plan. Any other server that speaks Trakt's API, such as a proxy, can be
  given with `TraktEnvironment(apiURL:authURL:)`. The sign-in page takes its scheme, host, port and
  path from the auth URL.

### Removed
- **`TraktManager(staging:…)`.** Trakt's documentation lists only production and premium, and its
  staging hosts (`api-staging.trakt.tv`, `staging.trakt.tv`) no longer resolve. Drop the argument
  for production. A server of your own can be given with `TraktEnvironment(apiURL:authURL:)`.

### Fixed
- Documentation matches Trakt's current authentication guide: access tokens last 7 days, and each
  refresh token can only be used once. Token expiry still comes from each response's `expires_in`.

## [3.12.0]

### Removed
- **Custom lists no longer support people.** Trakt dropped people from custom lists without
  announcement: its replies to `POST /users/{id}/lists/{list_id}/items` and `.../items/remove` no
  longer contain `people` anywhere, so `ListItemPostResult` and `RemoveListItemResult` failed to
  decode with `DecodingError.keyNotFound` — every add to or removal from a list threw, even though
  Trakt had applied it.

  Breaking: `people` is gone from `ListItemPostResult.ObjectCount`, `ListItemPostResult.NotFound`,
  `RemoveListItemResult.Deleted` and `RemoveListItemResult.NotFound`, and the `people:` parameter is
  gone from `addItemsToList` and `removeItemsFromList` (both the current-user and the per-user
  versions).

  Lists no longer return people either, so `TraktListItem.person` and `ListItemType.people` are
  removed too. `TraktListItem` is shared with the watchlist and favorites endpoints, which only
  ever held movies, shows, seasons and episodes.

- **`PeopleResource.containingLists(type:sort:)`** (`GET /people/{id}/lists/{type}/{sort}`): with no
  lists able to hold people, Trakt answers it with an empty list.

- **`PeopleResource.refresh()`, `MoviesResource.refreshMetadata()` and
  `ShowsResource.refreshMetadata()`** (`POST /people|movies|shows/{id}/refresh`): Trakt removed these
  endpoints on 2026-10-13 ([trakt/trakt-api#997](https://github.com/trakt/trakt-api/pull/997)).

## [3.11.2]

### Fixed
- **A refresh that fails with HTTP 5xx now surfaces as `TraktClientError.invalidRefreshToken`.**
  Trakt can answer `POST /oauth/token` for a stale session with an undocumented `500` and an empty
  `{}` body — observed for a session idle about four weeks — and does so on every attempt. As a raw
  `APIError.serverError` it was not an auth error, so apps failed sync silently and never offered
  sign-in, the only way out. Cloudflare's 520–522 still surface as `TraktAPIError.cloudflareError`.

  `APIError.serverError` covers all of 500–599, so a genuine Trakt outage (502/503/504) during a
  refresh also asks the user to sign in again.

  Scoped by construction, like the 400 mapping: a 5xx from any other endpoint is untouched.

## [3.11.1]

### Fixed
- **A refresh token rejected with HTTP 400 now surfaces as `TraktClientError.invalidRefreshToken`.**
  Trakt documents `POST /oauth/token` as returning 200 or 400, and reports a dead grant with a 400
  carrying `invalid_grant` — the refresh token was expired, revoked, de-authorized, or, since
  Trakt's refresh tokens are single-use, already spent. `refreshToken(using:)` mapped only 401, so
  that 400 escaped as a plain `APIError.badRequest`: indistinguishable from an ordinary request
  failure, leaving callers to retry a token that could never work and never prompting the user to
  sign in again. 401 is still mapped as well.

  This covers all three refresh paths — the explicit `refreshTokenIfNeeded()`, the proactive refresh
  before an authenticated request, and the 401-triggered refresh inside `fetchData` — the last two of
  which rethrow out of the original request, where a caller cannot classify them.

  Scoped by construction: `refreshToken(using:)` only ever calls `auth().getAccessToken(from:)`, so a
  400 from any other endpoint is untouched.

### Added
- **Keychain write failures are logged.** `KeychainTraktAuthentication` discarded the `Bool` returned
  by `MLKeychain.setString`. Because Trakt's refresh tokens are single-use, a save that fails after a
  successful refresh loses the replacement for a token that is already spent, which locks the user
  out of syncing until they sign in again. No cause for such a failure is known; this logs it so it
  is visible rather than inferred.

### Changed
- Requires SwiftAPIClient 1.7.1, which fixes `Retry-After` parsing and logs error response bodies.

## [3.11.0] - 2026-08-09

Hardening against Trakt's 2026 API changes: a `limits` schema that keeps moving, and the
body-less 420/423 responses whose only detail arrives in headers.

### Changed
- **`AccountSettings.limits` is now `Optional`, and an undecodable `limits` object no longer fails
  the whole settings call.** Trakt documents `limits` as nullable and every limit inside it as
  required, so the members of `Limits` stay non-optional. But the schema is actively changing —
  the published OpenAPI spec already omits keys the live API returns — so `AccountSettings` now
  decodes the `limits` key leniently: a payload that breaks the documented contract degrades to
  `nil` instead of taking `user`, `connections` and `sharing_text` down with it. The lenient path
  is scoped to decoding failures of the `limits` sub-tree; every other key still decodes strictly.
  Treat `nil` as "unknown" (and therefore "allow"), never as zero.
- **BREAKING**: `TraktAPIError.accountLimitExceeded` now carries `(limit: Int?, isVIP: Bool?)`,
  parsed from the `X-Account-Limit` and `X-VIP-User` headers a 420 sends in place of a body.
  Callers can show the real limit and decide whether a VIP upsell makes sense. Pattern matches
  that ignore the payload (`case .accountLimitExceeded:`) are unaffected; constructing or
  equating the case is.
- **BREAKING**: `TraktAPIError.accountLocked` now carries `(deactivated: Bool)`, from the
  `X-Account-Deactivated` header, so apps can tell a locked account from a deactivated one.
  Same source-compatibility note as above.
- 423's `errorDescription` now follows Trakt's current guidance — email `support@trakt.tv` —
  replacing the obsolete link to the archived api-help issue.

### Added
- Case-insensitive header helpers on `HTTPURLResponse` (`intHeaderValue(forName:)`,
  `boolHeaderValue(forName:)`) used to read the 420/423 headers. Boolean headers accept
  `true`/`false`, `1`/`0`, and `yes`/`no`; anything unrecognized reads as `nil` rather than a guess.

## [3.10.0] - 2026-08-07

Aligns the people and credits models with what the API actually returns. Every change below was
found by inspecting live responses — Trakt's documentation is behind the API in several places, and
in one case a field the docs never mentioned had been silently dropped since it was added.

### Fixed
- **`/people/{id}/shows` no longer throws for anyone with a crew credit.** Trakt stopped sending
  `episode_count` on that endpoint's crew entries. `PeopleTVCrewMember.episodeCount` was a
  non-optional `Int` and `CastAndCrew.init(from:)` uses `try`, so a single missing key threw away
  the **entire response** — including the person's cast credits. A person with one directing credit
  decoded to nothing at all.
- **`created by` is no longer discarded.** `CastAndCrew` decoded the `crew` object against eleven
  hardcoded department keys taken from the documentation. Trakt returns a twelfth, `created by`, on
  both `/shows/{id}/people` and `/people/{id}/shows`, and it is documented on neither — so a
  series' creators were dropped at decode time. Crew is now decoded dynamically and any department
  survives, known or not.
- **Image URLs are loadable.** Trakt returns scheme-less paths (`media.trakt.tv/images/…`). These
  parsed into `URL` values with `scheme == nil` — decoding succeeded and the request then failed at
  load time. `TraktImages` now normalizes to `https://` while decoding; the type stays `[URL]`.

### Added
- `CastAndCrew.crewByDepartment: [String: [Crew]]`, with the eleven existing named accessors kept as
  computed properties over it, plus `createdBy`.
- `Person`: `socialIds` (new nested `SocialIDs` — `twitter`, `facebook`, `instagram`, `wikipedia`,
  returned as bare handles and a wiki page title, not URLs), `gender`, `knownForDepartment`,
  `updatedAt`, `images`, `height` (`Double?` — real values include `179.07`).
- `ID.plex` (nested `Plex`, with individually-nullable `guid` and `slug`).
- Credit-level fields, which differ per endpoint and are added only where Trakt sends them:
  `TVCastMember` gains `character`, `order` and `images`; `TVCrewMember` gains `job` and `images`;
  `PeopleTVCastMember` and `PeopleTVCrewMember` gain `character` / `job`. The singular forms are
  Trakt's own "display this one" pick alongside the existing arrays.

### Changed
- **BREAKING**: `PeopleTVCrewMember.episodeCount`, `PeopleTVCastMember.episodeCount` and
  `PeopleTVCastMember.seriesRegular` are now optional, matching responses that omit them.
- `cast`, `guest_stars` and `crew` arrays decode element-wise through an internal failable wrapper,
  so one malformed credit drops that row instead of the whole response. `characters` and `jobs`
  default to `[]` rather than becoming optional, which gives the same never-lose-the-response
  property without a source break.
- `CastAndCrew.encode(to:)` is unchanged but now documented as lossy — it writes back only `cast`
  and three crew departments, and does not round-trip.

### Tests
- Fixtures captured from live responses: a show and an episode with a `created by` department and
  credit-level images, a show runner's credits whose crew entries have no `episode_count`, and a
  person with every new field populated.
- Key-canary tests assert the exact key set of each cast, crew and person node per fixture, so a
  field Trakt adds fails a test **by name** rather than being silently ignored.

## [3.9.0] - 2026-07-27

### Added
- `TraktList.user` — the list's owner, returned by every list-reading endpoint (search,
  trending, popular, a user's lists, list summary). Optional defensively for write-style
  responses. Callers that previously decoded `/search/list` with a custom type just to reach
  the owner can now use `TraktSearchResult.list?.user` directly.

### Changed
- **BREAKING**: `User.IDs.slug` is now `String?`, matching Trakt's own data: the placeholder
  account that owns Trakt's *official* lists (`"type": "official"`) has
  `"ids": {"slug": null, "trakt": 0}`. The field will be populated for real users; treat a
  missing slug as "not addressable by username" (official lists can only be addressed by list
  id, never as `users/{slug}/lists/{list}`). Without this, one official list in a response —
  they appear throughout list search/trending/popular — failed the entire page's decode.

## [3.7.0] - 2026-07-06

Updated to SwiftAPIClient 1.7.0, which reworks the auth lifecycle so that an
**expired token is now a signed-in state** rather than an error. This fixes a
class of bugs where authenticated users were forced to re-authenticate (e.g.
daily, once the 24-hour access token expired). See the
[v3.6 → v3.7 migration guide](docs/migrations/v3.6-to-v3.7.md) for details.

### Fixed
- Authenticated users could be pushed back through the sign-in flow after their access token expired. Previously, loading an expired token threw, so the cached auth state never populated and the user appeared signed-out even though a valid (single-use) refresh token was stored. Expired-but-authenticated is now a first-class signed-in state (`isSignedIn == true`) that refreshes on demand via the `AuthCoordinator`.
- Reinstall recovery: the Keychain survives an app reinstall but the UserDefaults expiration date does not. A missing expiration date is now treated as an expired state (`Date.distantPast`) that triggers a refresh, instead of throwing and signing the user out.

### Changed
- **BREAKING**: `Route.fetchAllPages()` now returns `PagedFetchResult<Element>` instead of `Set<Element>`. Access items via `.items`, and check `.isComplete` / `.failedPages` to detect partial fetches (a later-page failure now surfaces the partial data instead of being silently swallowed). A new `retryLimit:` parameter is forwarded to each page request — pass `0` to fail fast instead of sleeping through Trakt's rate-limit `retry-after`.
- **BREAKING**: `TraktManager.checkToRefresh()` is renamed to `refreshTokenIfNeeded()`. The behavior is the same — refresh the access token if it has expired — but the name reflects that it's only for authenticated flows and that non-authenticated requests work without it.
- **BREAKING**: Custom `TraktAuthentication` implementations must update `getCurrentState()`. It is now non-throwing and returns `AuthenticationState?` (`async -> AuthenticationState?`). Return whatever credentials exist — **even expired ones** — and return `nil` only when nothing is stored. Expiry is read from `AuthenticationState.isExpired`, not from an error.
- **BREAKING**: `AuthenticationError.tokenExpired(refreshToken:)` and `.noStoredCredentials` are removed (both were re-exported through TraktKit's `AuthenticationError` typealias). Expiry is now `AuthenticationState.isExpired`; missing credentials are a `nil` state. `.notConfigured` is the only remaining case.
- **BREAKING** (advanced): `TraktManager.mutableRequest(forPath:withQuery:isAuthorized:withHTTPMethod:body:)` is now `async` so it can await the coordinator's first storage load. Direct callers must add `await`.
- `KeychainTraktAuthentication` now returns expired credentials as state instead of throwing, and treats a missing expiration date as an expired state (`Date.distantPast`) rather than an error.
- Updated to SwiftAPIClient 1.7.0.

### Migration Guide
```swift
// fetchAllPages — Before (3.6.x): returned Set<Element>
let shows: Set<TraktWatchedShow> = try await traktManager.sync()
    .watchedShows()
    .limit(100)
    .fetchAllPages()

// fetchAllPages — After (3.7.0): returns PagedFetchResult<Element>
let result = try await traktManager.sync()
    .watchedShows()
    .limit(100)
    .fetchAllPages()
let shows: Set<TraktWatchedShow> = result.items
if !result.isComplete {
    // Some pages failed; inspect result.failedPages before treating items as complete.
}

// Refresh — Before
try await traktManager.checkToRefresh()
// Refresh — After
try await traktManager.refreshTokenIfNeeded()

// Catching auth errors — Before
do {
    try await traktManager.refreshTokenIfNeeded()
} catch AuthenticationError.tokenExpired {
    // ...refresh path
} catch AuthenticationError.noStoredCredentials {
    // ...show sign-in
}
// Catching auth errors — After: expiry is no longer an error.
// refreshTokenIfNeeded() refreshes an expired token internally and throws
// TraktClientError.userNotAuthorized only when no credentials are stored.
do {
    try await traktManager.refreshTokenIfNeeded()
} catch TraktClientError.userNotAuthorized {
    // ...show sign-in (genuinely no stored credentials)
}
```

## [3.6.1] - 2026-06-27

### Fixed
- Token refresh now consistently routes through the shared `AuthCoordinator`, so concurrent refreshes are coalesced into a single request. This avoids reusing Trakt's now single-use refresh tokens across siblings/instances that share a coordinator.

## [3.6.0] - 2026-06-21

### Added
- Filled in missing properties on `TraktShow`, `TraktEpisode`, and `TraktMovie` to match the fields Trakt returns.

## [3.5.0] - 2026-05-27

### Added
- `ExtendedType.progress` — sends `?extended=progress` on the watched endpoints. As of Trakt's May 2026 API change, `extended=full` no longer returns the `seasons` array on watched shows; combine `.extend(.Full, .progress)` to retain per-episode watched data.

### Changed
- **BREAKING**: The Trakt watched endpoints became paginated on May 30, 2026. Three route signatures changed accordingly:
  - `SyncResource.watchedShows()` → `Route<PagedObject<[TraktWatchedShow]>>` (was `Route<[TraktWatchedShow]>`)
  - `SyncResource.watchedMovies()` → `Route<PagedObject<[TraktWatchedMovie]>>` (was `Route<[TraktWatchedMovie]>`)
  - `UsersResource.watched(type:)` → `Route<PagedObject<[TraktWatchedItem]>>` (was `Route<[TraktWatchedItem]>`)

  Callers must now use `.fetchAllPages()` (or paginate explicitly) and access results via `.object`. Default page size is 100; max is 250. Trakt may serve fewer items than requested for `extended=progress` — `SwiftAPIClient.fetchAllPages` handles that automatically when both `X-Pagination-Limit` and `X-Pagination-Item-Count` are sent (which Trakt does).
- Updated to SwiftAPIClient 1.6.0.

### Migration Guide
```swift
// Before
let shows = try await traktManager.sync()
    .watchedShows()
    .extend(.Full)
    .perform()

// After — paginated + .progress for seasons array
let shows: Set<TraktWatchedShow> = try await traktManager.sync()
    .watchedShows()
    .extend(.Full, .progress)
    .limit(100)
    .fetchAllPages()

// Single-page access is still possible
let firstPage = try await traktManager.sync()
    .watchedShows()
    .extend(.Full, .progress)
    .limit(100)
    .page(1)
    .perform()
let shows = firstPage.object
print("Page \(firstPage.currentPage) of \(firstPage.pageCount) — \(firstPage.itemCount ?? 0) total")
```

See https://github.com/trakt/trakt-api/discussions/775 for the upstream announcement.

## [3.4.0] - 2026-05-26

### Added
- `TraktManager.init(..., sharedAuthCoordinator:)` — construct a sibling `TraktManager` that shares auth state and coalesces token refreshes with another manager. Useful when running a second `URLSession` against the same account (e.g., a dedicated session for background sync).

### Changed
- Updated to SwiftAPIClient 1.5.1. `TraktManager` now reads and writes credentials through the shared `AuthCoordinator` instead of holding its own storage reference. Internal change; no caller migration required.

## [3.3.2] - 2026-04-20

### Fixed
- `KeychainTraktAuthentication.updateState` was not updating its in-memory `expirationDate`. After a token refresh the cached expiration could drift from what was written to UserDefaults until the next process restart, causing proactive-refresh decisions to be made against a stale value.

### Changed
- Updated to SwiftAPIClient 1.4.1.

## [3.3.1] - 2026-04-16

### Changed
- Updated to SwiftAPIClient 1.4.0.
- Switched `Package.swift` to declare `swiftLanguageModes: [.v6]`.

## [3.3.0] - 2026-04-11

### Added
- **BREAKING**: `TraktManager.init` now requires a `userAgent` parameter. The value is sent as the `User-Agent` header on every request — Trakt asks API clients to identify themselves with something like `MyAppName/1.0.0`. Existing call sites will fail to compile until they supply the new argument.

## [3.2.1] - 2026-03-08

### Fixed
- Added missing `import Foundation` to several model files (`DeviceCode`, `OAuthBody`, `TraktFavoritedMovie`, `TraktFavoritedShow`, `WatchlistUpdate`) that were transitively relying on other imports.

## [3.2.0] - 2026-02-25

### Added
- **Automatic token refresh support** - Tokens are now automatically refreshed when they expire within 1 hour or when requests fail with 401 errors
  - Proactive refresh: Refreshes tokens before they expire (configurable threshold, default 1 hour)
  - Reactive refresh: Automatically refreshes and retries on 401 Unauthorized errors
  - Powered by SwiftAPIClient 1.3.0's `TokenRefreshHandler` protocol
  - No code changes required - works automatically when authenticated

### Changed
- **BREAKING**: Renamed `TraktSpecificError` to `TraktAPIError` for improved clarity
- **BREAKING**: Renamed `TraktKitError` to `TraktClientError` for better distinction between client and API errors
- Updated to SwiftAPIClient 1.3.2 for automatic token refresh support

### Fixed
- Fixed typo in internal `StatusCodes.accountLocked` constant (was `acountLocked`)

**Migration Guide**: See [v3.1.x to v3.2.0](docs/migrations/v3.1-to-v3.2.md) for migration instructions.

## [3.1.1] - 2026-02-24

### Fixed
- Fixed return type for `/notes/{id}/item` endpoint

## [3.1.0] - 2026-02-22

### Added
- Added PKCE (Proof Key for Code Exchange) support for OAuth authentication
- Added `oauthURL(codeChallenge:)` method for PKCE-based authorization
- Added `getToken(authorizationCode:codeVerifier:)` method for token exchange with PKCE

### Fixed
- Fixed `TraktNoteItem` missing note information

### Changed
- Updated example app with latest API usage patterns

## [3.0.0] - 2026-02-21

### Removed
- **BREAKING**: Removed all deprecated completion handler methods (use async/await instead)

### Changed
- Renamed and reorganized files for better consistency across the project

### Added
- Added endpoint paths to function documentation for easier API reference lookup

### Fixed
- Fixed User endpoint return types
- Updated unit tests to reflect API changes

**Migration Guide**: Completion handler methods were deprecated in 2.0.0. Use the async/await equivalents introduced in 2.0.0.

## [2.0.1] - 2026-02-21

### Fixed
- Updated User endpoint return types
- Fixed unit tests

## [2.0.0] - 2026-02-21

### Added
- **NEW**: Full async/await API for all endpoints
- **NEW**: Resource-based API organization (`.movies`, `.shows`, `.users`, `.sync`, etc.)
- **NEW**: Route-based pattern with chainable methods (`.page()`, `.limit()`, `.extend()`)
- **NEW**: Built on new `SwiftAPIClient` framework for better modularity
- **NEW**: Pagination helpers: `fetchAllPages()` and `pagedResults()` for AsyncSequence support
- **NEW**: Certification endpoints
- **NEW**: Recommendation endpoints
- **NEW**: Scrobble endpoints
- **NEW**: Note endpoints
- **NEW**: Enhanced Comments endpoints
- **NEW**: Network endpoint
- **NEW**: Language endpoints
- **NEW**: Genres endpoints
- **NEW**: Countries endpoints
- **NEW**: Calendar endpoints
- **NEW**: Expanded List endpoints
- **NEW**: People endpoints with crew headshots
- **NEW**: Episode screenshots support
- **NEW**: Trakt image API support
- **NEW**: Checkin resource
- **NEW**: Additional User endpoints for lists and watchlist management
- **NEW**: Additional Sync endpoints
- **NEW**: Migration guide for upgrading from 1.x

### Changed
- **BREAKING**: Minimum deployment targets updated to iOS 16.0+, tvOS 16.0+, watchOS 9.0+, macOS 14.0+
- **BREAKING**: Swift 6.0 now required
- **BREAKING**: All endpoint methods now return `Route<T>` instead of accepting completion handlers
- **BREAKING**: Result types changed from `ObjectResultType` to `PagedObject<T>`
- Improved authentication handling with refactored authentication class
- Enhanced testability with better API customization

### Deprecated
- All completion handler-based methods (removed in 3.0.0)

### Fixed
- Fixed decoding of account settings with optional values
- Fixed various model decoding issues

**Migration Guide**: See [v1.x to v2.0](docs/migrations/v1-to-v2.md) for detailed migration instructions.

## [1.5.7] and Earlier

Earlier versions did not maintain a detailed changelog. See [Git history](https://github.com/MaxHasADHD/TraktKit/commits/master) for changes in 1.x versions.

[3.2.0]: https://github.com/MaxHasADHD/TraktKit/compare/3.1.1...3.2.0
[3.1.1]: https://github.com/MaxHasADHD/TraktKit/compare/3.1.0...3.1.1
[3.1.0]: https://github.com/MaxHasADHD/TraktKit/compare/3.0.0...3.1.0
[3.0.0]: https://github.com/MaxHasADHD/TraktKit/compare/2.0.1...3.0.0
[2.0.1]: https://github.com/MaxHasADHD/TraktKit/compare/2.0.0...2.0.1
[2.0.0]: https://github.com/MaxHasADHD/TraktKit/compare/1.5.7...2.0.0
[1.5.7]: https://github.com/MaxHasADHD/TraktKit/releases/tag/1.5.7
