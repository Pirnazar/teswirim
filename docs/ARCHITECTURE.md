# Architecture — Teswirim

## Module Layout
- **`Teswirim/Core/`** (UIKit/SwiftUI-independent, compiled into both `TeswirimCore` and the Xcode app):
  - `Models.swift`: Domain entities keyed by `(site, id)` (`ItemKey`, `ConversationKey`, etc.).
  - `HTTP.swift`: Separate `URLSession` and cookie jar per site, plus `InFlightRequests` deduplication for concurrent GET calls.
  - `TurboStream.swift` & `HTMLBlocks.swift`: Custom decoder for React Router `*.data` turbo-stream payloads (Makalam) and HTML-to-block parser for articles.
  - `FeedMerger.swift` & `FeedController.swift`: Chronological/ranked multi-source feed merging, source error isolation, and pagination horizon logic.
  - `FeedSnapshotStore.swift`: Disk snapshot cache (up to 3 days old) for instant cold-start rendering (`Täzelenýär…`).
  - `Coordinators.swift`: Draft persistence per site (`Application Support`), publish flow (`.publishing` lock + lost-response verification), and `ChatSendCoordinator`.
  - `Replies.swift`, `RichContent.swift`, `Social.swift`, `Moderation.swift`, `Activity.swift`, `Realtime.swift`, `SecretStore.swift`, `L10n.swift`, `JSONValue.swift`.
- **`Teswirim/API/`**:
  - `SiteClient.swift`: Shared client abstractions/protocols.
  - `TeswirlerClient.swift`: NestJS REST client (`https://api.teswirler.com`, `{"data": ...}` envelope, JWT bearer + serialized `/auth/refresh` with mobile `returnTokens: true` + cookie fallback, reposts & quotes, pikir editing, comment likes/deletes, `/conversations/unread-count` & chat deletion, `/pikirler/hashtag/{tag}`, topics, online users, saved/liked lists, followers/following, personal block/mute/reports, `/auth/google/token`, `/notifications/push-token`).
  - `MakalamClient.swift`: React Router loader (`*.data` / `_routes=`) + Django session/CSRF client (`POST /login/_.data`, `POST /posts/action`, `POST /posts/upload`, `/chat-api/*`, Centrifugo WebSocket `wss://makalam.com/connection/websocket`).
  - `MakalamRESTClient.swift`: optional JSON REST client using `/api/*`, Bearer authentication, a persistent device ID and optional official client registration. The web transport is selected by default while the REST feed and article endpoints return HTTP 403 to Teswirim.
- **`Teswirim/Platform/`**:
  - `KeychainStore.swift`: Keychain storage (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), one item per site.
- **`Teswirim/App/` & `Teswirim/UI/`**:
  - `AppModel.swift`, `TeswirimApp.swift`, `NotificationService.swift`, `TypingSession.swift`.
  - Four-tab `TabView` (`Pikirler`, `Makalalar`, `Hatlar`, `Gözleg`) with independent `NavigationStack`s preserved in `TabRouter`. Compose opens in a modal sheet. The theme uses semantic iOS colors, Dynamic Type, and serif article typography.
  - `UI/Feed/` (`FeedScreen`, `FeedStore`, `DetailViews`, `PostActions`, `ModerationStore`, `ModerationSheet`, `ReplyComposer`, `RichBlocks`, `EditPostSheet`), `UI/Chats/` (`ChatsScreen`, `ChatsStore`, `ChatView`, `ChatExtras`), `UI/Compose/` (`ComposeScreen`, `ComposeModel`), `UI/Profile/` (`ProfileView`), `UI/Notifications/` (`NotificationsScreen`, `NotificationsStore`), `UI/Search/` (`SearchScreen`), `UI/Account/` (`AccountViews`), `UI/MediaViewer.swift`, `UI/RemoteImage.swift`, `UI/Theme.swift`, `UI/Navigation.swift`.

## Data Flow & Site Integrations
1. **Feed Merging (`FeedMerger`)**:
   - Teswirler (`/pikirler?sort=latest`, `/blogs?sort=latest`, `take=40`) is chronological with cursor pagination.
   - Makalam (`/_.data`, `/feed/page/?source=for_you&cursor=...`) is popularity-ranked; pages can return items newer than prior pages.
   - Makalam does not block the chronological horizon when combined with Teswirler; late-arriving newer Makalam items are held behind a `"Ýene N ýazgy"` banner instead of shifting visible rows mid-scroll.
   - Pikirler and Makalalar share Makalam's raw page cache (15s for page 1, 2m for subsequent pages).
2. **Authentication & Session Management**:
   - **Teswirler**: `POST /auth/login` uses `X-Auth-Transport: cookie`, returns an access token, and sets the refresh cookie. The client attempts renewal about 60 seconds before JWT expiry. Concurrent requests share one refresh. The session is cleared when `/auth/refresh` returns HTTP 401 with JSON `statusCode: 401`.
   - **Makalam**: `GET /login/_.data` provides `csrftoken` cookie + `csrfToken`; `POST /login/_.data` establishes Django cookie session. Chat API uses `X-Chat-User` extracted from `sub` of `POST /chat-api/realtime/token`.
   - **Makalam REST**: `POST /api/authentication/login/` requests token mode, and `GET /api/authentication/session/` validates the session. Build setting `MAKALAM_REST_ENABLED=YES` enables this transport for approved test builds. REST session credentials use the separate Keychain item `makalam.rest.session`.
   - **Google OAuth**: Unsupported in native app (server-side browser redirect flow on both sites without PKCE/custom-scheme code exchange).
3. **Realtime & Notifications**:
   - Makalam chats subscribe to Centrifugo (`chat:user#{id}` and `typing:{id}`), backed by 20s polling fallback.
   - Teswirler chats poll every 5s (Socket.IO is not implemented in-app).
   - Push notifications (APNs) are not supported by either backend (Web Push only); `NotificationService` + `ActivityPlanner` poll every ~1 min in foreground and via `BGAppRefreshTask` in background, firing local notifications.
4. **Teswirler moderation**:
   - The client reads the signed-in account's role from `/auth/me`. `ModerationPolicy` exposes actions on Teswirler for moderator and admin accounts. The server authorizes each request.
   - `ModerationCoordinator` checks the server after ambiguous write failures. A list can confirm deletion only after its shape and pagination show that the relevant results are complete.
5. **Testing (`TeswirimTests/`)**:
   - SwiftPM tests cover session rotation, moderation role checks and endpoint handling, feed merging, chat, parsing, and other core behavior. Anonymous API fixtures are in `TeswirimTests/Fixtures/`.
