# Project Context — Teswirim

## Purpose
Teswirim is a native iOS (SwiftUI, iOS 17+) client unifying **makalam.com** and **teswirler.com** into a single four-tab reader and social client (**Pikirler**, **Makalalar**, **Hatlar**, **Gözleg**) with a compose sheet. Its primary UI language is Turkmen (`developmentRegion = tk`), with Russian localization (`Teswirim/Resources/Localizable.xcstrings`).

## Tech Stack
- **Language / Frameworks**: Swift 5.9+ (`swift-tools-version:5.9` in `Package.swift`), SwiftUI (iOS 17+), Foundation / URLSession, AVFoundation (video thumbnails/playback), Security (Keychain), BackgroundTasks (`BGAppRefreshTask`), UserNotifications.
- **Build Systems**:
  - `Teswirim.xcodeproj` (Xcode 16+ file-system synchronized groups; scheme `Teswirim` shared in `xcshareddata/`).
  - `Package.swift` (`TeswirimCore` library, `LiveCheck` executable, `TeswirimCoreTests` target) for cross-platform testing on Windows/Linux/macOS.
- **CI / Distribution**: GitHub Actions (`.github/workflows/ios.yml`) on `macos-26` with Xcode 26.5, targeting `dev.pirnazar.teswirim` (`MARKETING_VERSION = 1.0.0`, `Config/App.xcconfig`), with optional TestFlight upload using `APPLE_TEAM_ID`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_PRIVATE_KEY`.

## Repository

- The repository is [Pirnazar/teswirim](https://github.com/Pirnazar/teswirim) and its default branch is `main`.
- Keep `data.txt` and `Config/Local.xcconfig` local. The checked-in `Config/Local.xcconfig.example` shows how to configure local signing (`DEVELOPMENT_TEAM`).

## How to Run & Test
- **Windows (Core + API tests & live read-only check)**:
  ```powershell
  Tools\swift-win.cmd test --build-system native
  Tools\swift-win.cmd run --build-system native LiveCheck
  ```
- **macOS / Linux (SwiftPM)**:
  ```bash
  swift test
  swift run LiveCheck
  ```
- **macOS (Xcode iOS app & simulator tests)**:
  ```bash
  xcodebuild -project Teswirim.xcodeproj -scheme Teswirim \
    -destination 'platform=iOS Simulator,name=iPhone 16' build test
  ```
- **Authenticated API shape probe (interactive, user-run)**:
  `python Tools/probe_auth.py teswirler` or `python Tools/probe_auth.py makalam` (prints JSON field shapes only, no values).

## Existing Documentation & Archives
- [README.md](../README.md) — comprehensive Russian specification covering setup, site reverse-engineering notes, feature matrix, performance, test results, and manual macOS verification checklist.
- [Config/App.xcconfig](../Config/App.xcconfig) & [Config/Teswirim-Info.plist](../Config/Teswirim-Info.plist) — versioning, bundle ID, background task config.
