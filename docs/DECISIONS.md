# Architectural & Design Decisions — Teswirim

| Decision | Status | Rationale & Verification |
|---|---|---|
| **Platform-independent `TeswirimCore` via `Package.swift`** | **Verified** | Excludes `UI`, `App`, `Platform`, `Resources` so `Core` and `API` compile and run `XCTest` + `LiveCheck` on Windows/Linux/macOS (`Package.swift`, `Tools/swift-win.cmd`). |
| **Strict `(site, id)` composite keys (`ItemKey`, `ConversationKey`)** | **Verified** | Both sites share overlapping numeric/slug IDs and usernames; composite keys prevent collisions across feeds, drafts, and chats (`Teswirim/Core/Models.swift`, `README.md`). |
| **Custom Turbo-Stream decoder (`TurboStream.swift`) for Makalam** | **Verified** | Makalam has no public JSON REST API and exposes SSR loader data via `*.data` turbo-stream responses; parsed locally without a JS runtime (`TeswirimTests/Fixtures/*.data`). |
| **Do not let ranked Makalam feed block chronological Teswirler horizon** | **Verified** | Live measurements showed Makalam page 2 contains newer posts than page 1; Makalam loads in parallel and buffers late newer items behind `"Ýene N ýazgy"` to prevent scroll jumps (`FeedMerger.swift`, `README.md`). |
| **Use SwiftUI `List` without `scrollPosition(id:)` anchor for feeds** | **Verified** | `LazyVStack` + `scrollPosition` caused top-of-feed scroll jitter against pinned filters/refresh (`FeedScreen.swift`, `README.md`). |
| **Single-flight Teswirler token refresh** | **Verified** | Teswirler refresh tokens are single-use; concurrent `/auth/refresh` calls previously caused self-logout. Serialized refresh + proactive pre-`exp` refresh verified by `SessionRefreshTests.swift`. |
| **Use `_routes=<route>` query on Makalam detail/profile loaders** | **Verified** | Avoids executing/transferring the root loader on every detail/profile open, reducing latency (`README.md`). |
| **Local polling + `BGAppRefreshTask` instead of APNs push** | **Verified** | Neither Teswirler nor Makalam backends support iOS APNs device registration/delivery; both only implement Web Push (`NotificationService.swift`, `Activity.swift`). |
| **Google Sign-In omitted with explicit UI state** | **Verified** | Both sites use browser-cookie OAuth redirects without native PKCE/token-exchange endpoints (`README.md`, `AccountViews.swift`). |
| **Use `https://github.com/Pirnazar/teswirim` with bundle ID `dev.pirnazar.teswirim`** | **Verified** | Confirmed in `Config/App.xcconfig` and `.github/workflows/ios.yml` (`IOS_BUNDLE_ID`). |
| **Makalam & Teswirler authenticated write endpoints inferred from web client JS** | **Partially Verified / Unexecuted Live** | Endpoints (`POST /posts/action`, `/posts/upload`, `/chat-api/*`, `POST /pikirler`, etc.) were verified structurally via web JS/bot code and unit tests, but not executed against production with a live test account (`README.md`). |
