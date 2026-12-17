# Progress — Teswirim

Chronological summary of completed work (verified against Git history, `README.md`, and source files on disk).

## Completed Milestones
1. **Core Architecture & Multi-Site Feeds** (prior to `a580dbe`):
   - Built SwiftPM core (`TeswirimCore`), dual `TeswirlerClient` + `MakalamClient`, `TurboStream` decoder, `HTMLBlocks` reader, `FeedMerger`, `FeedSnapshotStore`, and `ImagePipeline` (`RemoteImage.swift`).
   - Configured Xcode 16 project (`Teswirim.xcodeproj`), `Config/App.xcconfig` (`dev.pirnazar.teswirim`), localization (`Localizable.xcstrings`), and GitHub Actions workflow (`.github/workflows/ios.yml`) with CI + TestFlight support (`fix-testflight-signing` merged).
2. **Replies, Media, Performance & Site Links** (`a580dbe`, PR #3):
   - Full-depth nested reply threads (`Replies.swift`), Teswirler mp4 video thumbnails & fullscreen player, Makalam quotes/link previews/match cards, photo viewer with pinch-zoom, in-app `SiteLink` routing, and concurrent request batching + `InFlightRequests`.
3. **Chat Media, Deep Threads & Session Stability** (`bf549f5`, `6df5793`, PR #4 `3069976`):
   - Teswirler chat photo/video uploads, Makalam multi-photo chat attachments & message replies, and single-flight Teswirler `/auth/refresh` fix (`SessionRefreshTests.swift`).
4. **Notifications Page** (`10bd992`, PR #5 `cfd29cc`):
   - Unified notifications inbox screen (`NotificationsScreen.swift`, `NotificationsStore.swift`) with site filter, mark-read / read-all, and foreground + `BGAppRefreshTask` local notifications (`NotificationService.swift`, `Activity.swift`).
5. **Chat Read Ticks, Reactions, Typing & Loading UX** (`a3ed620`, `6665507`, `46edf76`):
   - UTC timestamp parsing and 24h formatting, read receipt ticks (`ChatReadTests.swift`), message deletion, emoji reactions, Makalam Centrifugo typing indicator (`TypingSession.swift`), and single-spinner loading cleanup.
6. **Social Actions, Search, Hashtags & Realtime Chat** (`f925f02`, `3155609`, `0253d81`, merged in PR #8):
   - Optimistic likes, Makalam reposts, Teswirler bookmarks, poll voting, edit/delete posts, profile follow/unfollow (`Social.swift`, `PostActions.swift`, `EditPostSheet.swift`).
   - Dual-site search (`SearchScreen.swift`) and `#hashtag` pages.
   - Makalam chat message requests (`folder=requests`, accept/decline), new chat via people search, voice message playback, and Centrifugo realtime chat subscription (`Realtime.swift`).
7. **Windows Verification (as of 2026-11-22 in `README.md`)**:
   - All 45 Swift files parsed, `TeswirimCore` compiled, 81/81 SwiftPM unit tests passed, and `LiveCheck` verified anonymous endpoints on both sites.
8. **Teswirler In-App Moderation Tools** (2026-12-03):
   - Added `AccountRole`, `ModerationRule`, `ModerationActionPayload`, `ModerationPolicy`, and `ModerationCoordinator` (`Teswirim/Core/Moderation.swift`), with backward-compatible `Account.role` decoding and post-restore `/auth/me` role refresh.
   - Added Teswirler `/admin/*` and `/moderation/rules` endpoints to `TeswirlerClient` (content hide/restore/delete, article recommend/unrecommend, separate Pikir vs Blog comment delete routes, user status lookup and block/unblock, pending reports count probe, and timeout state reconciliation).
   - Added `ModerationStore` and `ModerationFormSheet` with `⋯` menus on Teswirler cards, detail toolbars, comments, and regular-user profiles. Added Turkmen and Russian strings and regression tests in `TeswirimTests/ModerationTests.swift`.
   - Added session regression coverage for timeouts and gateway responses during refresh in `TeswirimTests/SessionRefreshTests.swift`.
9. **Notification routing** (PR #10):
   - Unified notification destination routing, sign-in recovery and destination reloads. Added regression tests for notification taps.
10. **Makalam REST API and iOS redesign** (2026-12-17):
   - Added a REST client for feeds, articles, bookmarks, chats, profiles, search and notifications. The web client remains the default. The REST client uses a separate session and can be selected explicitly for integration testing.
   - Public `/api/info/` and `/api/info/client/` returned HTTP 200 on 2026-12-17. The REST feed and article routes returned HTTP 403, and the existing web loader returned HTTP 200.
   - Introduced a dedicated search tab, a compose sheet, native navigation titles, Dynamic Type styles and semantic colors. Tests cover REST request construction and session isolation.
