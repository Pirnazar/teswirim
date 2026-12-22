# TODO & Open Gaps — Teswirim

## Unfinished Verification & Testing

- [ ] **Moderation on iOS**: Exercise the role-specific menus and confirmation forms on the simulator or a device.
- [ ] **Manual simulator UI verification**:
  - Tab state & scroll preservation across 5+ feed pages (`Pikirler`, `Makalalar`, filters).
  - Offline recovery (`"Gaýtala"` banner), `"Ýene N ýazgy"` reveal without scroll jump, and cold-start snapshot hydration (`"Täzelenýär…"`).
  - Draft persistence across app restarts in `Ýaz`.
  - Profiles, repost attribution (`Repostlar`), video playback, polls, quotes, and photo pinch-zoom.
  - VoiceOver and Dynamic Type review (fonts currently use fixed sizes matching `makalam.com`).
- [ ] **Live authenticated testing with dedicated test accounts** (neither login nor write endpoints have been executed against production accounts yet):
  - Run `python Tools/probe_auth.py teswirler` and `python Tools/probe_auth.py makalam` to verify authenticated JSON field shapes.
  - Verify Teswirler login, post/comment creation with photo, lost-response recovery (`Network Link Conditioner -> 100% Loss`), chat send/read ticks, and single-flight refresh.
  - Verify Makalam login, multi-photo post (`1-6` photos), nested replies, chat photos/voice/requests/realtime, likes/reposts/votes/edit/delete/follow.
  - Verify Teswirler moderation access (`GET /admin/reports/pending-count` with an iOS session) and all moderation write operations (`PATCH /admin/pikirler/{id}/block|unblock`, `DELETE /admin/pikirler/{id}`, `PATCH /admin/blogs/{id}/block|unblock|recommend`, `DELETE /admin/blogs/{id}`, `DELETE /admin/pikir-comments/{id}`, `DELETE /admin/blog-comments/{id}`, `PATCH /admin/users/{id}/block|unblock`) on a test environment.
  - Verify `BGAppRefreshTask` background notification checks on a physical iOS device.

## Known Operational & Backend Gaps
- [ ] **Backend dependencies (out of app scope, required on server side)**:
  - **APNs iOS Push**: Makalam has Web Push only; Teswirler exposes `POST|DELETE /notifications/push-token` (implemented in `TeswirlerClient`), pending Apple Developer APNs capability + server-side FCM/APNs bridge setup.
  - **Native Google OAuth**: Makalam has browser-only OAuth; Teswirler exposes `POST /auth/google/token` (`signInWithGoogle(idToken:)` implemented in `TeswirlerClient`), pending iOS Google Sign-In OAuth client ID setup.
  - **Makalam chronological public API & token auth**: Needed for strict chronological merging without cookie+CSRF scraping.
  - **Makalam REST availability**: Obtain approved API access for Teswirim and verify the feed, article, chat, notification and authenticated write responses. Run `Tools\swift-win.cmd run --build-system native LiveCheck --makalam-rest` before enabling `MAKALAM_REST_ENABLED` for builds.
  - **Teswirler `Idempotency-Key` / `clientId`** on `POST /pikirler` and `POST /conversations/{id}/messages`, plus published character limit in `/auth/me`.
  - **Teswirler server privacy bug noted during research** (`[Historical]`): `GET /users/{username}` reportedly returned `email` and `birthday` fields publicly in unauthenticated responses (the iOS app ignores them, but the server should strip them).
