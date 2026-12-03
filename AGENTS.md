# Teswirim — Operational Guide (AGENTS.md)

Native SwiftUI iOS 17+ client for **makalam.com** and **teswirler.com** (Turkmen primary UI, Russian secondary via `Teswirim/Resources/Localizable.xcstrings`), with a platform-independent SwiftPM core (`TeswirimCore`) testable on Windows, Linux, and macOS.

## Stack & Structure
- **iOS App**: SwiftUI (iOS 17+), `Teswirim.xcodeproj` (Xcode 16+ synchronized folders, `objectVersion 77`, bundle ID `dev.pirnazar.teswirim` in `Config/App.xcconfig`).
- **Core Library & CLI**: `Package.swift` (`TeswirimCore`, `LiveCheck`, `TeswirimCoreTests`) targeting iOS 17+ / macOS 14+ and cross-platform SwiftPM.
- **CI/CD**: `.github/workflows/ios.yml` (`macos-26`, Xcode 26.5, iPhone 17 simulator XCTest, Release build check, optional TestFlight upload).
- **Tools**: `Tools/swift-win.cmd` (Windows MSVC wrapper), `Tools/LiveCheck/main.swift` (anonymous live API checks), `Tools/probe_auth.py` (user-run read-only shape probe).

## Key Commands
- **Windows unit tests (Core + API)**:
  `Tools\swift-win.cmd test --build-system native`
- **Windows live anonymous API check**:
  `Tools\swift-win.cmd run --build-system native LiveCheck`
- **macOS / Linux SwiftPM**:
  `swift test` / `swift run LiveCheck`
- **macOS Xcode build & test**:
  `xcodebuild -project Teswirim.xcodeproj -scheme Teswirim -destination 'platform=iOS Simulator,name=iPhone 16' build test`

## Critical Gotchas & Rules
- **Windows Swift builds**: Always use `Tools\swift-win.cmd` with `--build-system native` (Swift 6.4 on Windows requires `vcvars64.bat` for `stdlib.h`, and the new build backend fails on `_Builtin_intrinsics`).
- **Site asymmetry**: Teswirler uses a NestJS REST API (`https://api.teswirler.com`, chronological cursor feeds with `?sort=latest`, JWT + single-use httpOnly refresh cookies). Makalam uses React Router SSR loaders (`*.data` turbo-stream format) and Django cookie+CSRF routes; its anonymous `for_you` feed is popularity-ranked (non-chronological).
- **Single-flight token refresh**: Teswirler refresh tokens are single-use. Never trigger concurrent `/auth/refresh` calls; token refresh is serialized inside the client (`SessionRefreshTests` covers this).
- **Site isolation**: All models, drafts, feeds, and conversations are keyed by `(site, id)`. Never merge or cross-post between Makalam and Teswirler.
- **Secrets & sensitive files**: Do not read, commit, or expose `data.txt` (gitignored local credentials noted in `README.md`) or `Config/Local.xcconfig`. Tokens/cookies belong strictly in iOS Keychain (`Teswirim/Platform/KeychainStore.swift`).
- **SwiftUI UI layer untested on Windows**: `Teswirim/UI`, `Teswirim/App`, and `Teswirim/Platform` are excluded from `Package.swift` and must be built/verified in Xcode on macOS / iOS Simulator.

## Documentation Index
- [Project Context](docs/PROJECT_CONTEXT.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Decisions](docs/DECISIONS.md)
- [Progress](docs/PROGRESS.md)
- [TODO](docs/TODO.md)
