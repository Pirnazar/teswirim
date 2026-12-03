import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
#if SWIFT_PACKAGE
@testable import TeswirimCore
#else
@testable import Teswirim
#endif

/// Fake Teswirler auth: refresh tokens are single-use (rotated on every refresh, an old one gets 401),
/// API calls accept only the current access token.
final class RotatingAuthServer: URLProtocol {
    enum RefreshFailure {
        case timeout
        case http(Int, String)
    }

    private static let lock = NSLock()
    private static var refreshToken = "refresh-1"
    private static var accessToken = "access-0-expired"
    private static var generation = 1
    private static var firstRefreshFailure: RefreshFailure?
    private(set) static var refreshCalls = 0
    private(set) static var rejectedRefreshes = 0

    static func reset(currentAccess: String = "access-1", firstRefreshFailure: RefreshFailure? = nil) {
        lock.lock(); defer { lock.unlock() }
        refreshToken = "refresh-1"; accessToken = currentAccess; generation = 1; refreshCalls = 0; rejectedRefreshes = 0
        self.firstRefreshFailure = firstRefreshFailure
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func body() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    override func startLoading() {
        let path = request.url?.path ?? ""
        var status = 200
        var json = #"{"data": {"items": [], "hasMore": false}}"#
        if path == "/auth/refresh" {
            let sent = (try? JSONValue(data: body()))?["refreshToken"]?.text
            Thread.sleep(forTimeInterval: 0.15) // make concurrent refreshes overlap, as on a real network
            Self.lock.lock()
            Self.refreshCalls += 1
            let failure = Self.firstRefreshFailure
            Self.firstRefreshFailure = nil
            switch failure {
            case .timeout:
                Self.lock.unlock()
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            case .http(let code, let body):
                status = code
                json = body
            case nil where sent == Self.refreshToken:
                Self.generation += 1
                Self.refreshToken = "refresh-\(Self.generation)"
                Self.accessToken = "access-\(Self.generation)"
                json = #"{"data": {"token": {"accessToken": "\#(Self.accessToken)", "refreshToken": "\#(Self.refreshToken)"}}}"#
            case nil:
                Self.rejectedRefreshes += 1
                status = 401
                json = #"{"statusCode": 401, "message": "Refresh token reused", "error": "Unauthorized"}"#
            }
            Self.lock.unlock()
        } else {
            Self.lock.lock()
            let valid = request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.accessToken)"
            Self.lock.unlock()
            if !valid { status = 401; json = #"{"message": "Unauthorized"}"# }
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class SessionRefreshTests: XCTestCase {
    private func accessToken(expiringIn seconds: Int) -> String {
        let payload = Data(#"{"sub":"me","exp":\#(Int(Date().timeIntervalSince1970) + seconds)}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        return "h.\(payload).s"
    }

    private func signedInClient(access: String) -> (TeswirlerClient, SessionVault) {
        let vault = SessionVault(store: MemorySecretStore(), site: .teswirler)
        vault.save(StoredSession(accessToken: access, refreshToken: "refresh-1",
                                 account: Account(site: .teswirler, userID: "me", username: "me", name: "Me")))
        let http = SiteHTTP(protocolClasses: [RotatingAuthServer.self])
        return (TeswirlerClient(vault: vault, http: http), vault)
    }

    /// The bug behind "signed out by itself": parallel requests with an expired token each refreshed; the second
    /// refresh reused the rotated token, got 401 and wiped the session.
    func testParallelRequestsWithExpiredTokenRefreshOnceAndStaySignedIn() async throws {
        RotatingAuthServer.reset()
        let (client, vault) = signedInClient(access: "access-0-expired")
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<5 {
                group.addTask { (try? await client.conversations(cursor: nil)) != nil }
            }
            var ok: [Bool] = []
            for await r in group { ok.append(r) }
            return ok
        }
        XCTAssertEqual(results, Array(repeating: true, count: 5), "every request succeeds after one refresh")
        XCTAssertEqual(RotatingAuthServer.refreshCalls, 1, "one refresh for all of them")
        XCTAssertEqual(RotatingAuthServer.rejectedRefreshes, 0, "no refresh with a used token")
        let restored = await client.restoredAccount()
        XCTAssertNotNil(restored, "still signed in")
        XCTAssertEqual(vault.load()?.refreshToken, "refresh-2", "the rotated token is saved for the next launch")
    }

    /// A token that is about to expire is refreshed before the request, so no 401 burst happens at all.
    func testTokenNearExpiryIsRefreshedAhead() async throws {
        let nearlyExpired = accessToken(expiringIn: 10)
        RotatingAuthServer.reset(currentAccess: nearlyExpired) // still accepted by the server right now
        let (client, _) = signedInClient(access: nearlyExpired)
        _ = try await client.conversations(cursor: nil)
        XCTAssertEqual(RotatingAuthServer.refreshCalls, 1, "refreshed before it expired")
    }

    func testProactiveRefreshTimeoutDoesNotImmediatelyResubmitTheToken() async throws {
        RotatingAuthServer.reset(firstRefreshFailure: .timeout)
        let (client, vault) = signedInClient(access: accessToken(expiringIn: -10))
        do {
            _ = try await client.conversations(cursor: nil)
            XCTFail("should report the timeout")
        } catch {
            XCTAssertEqual(error as? APIError, .uncertain)
        }
        XCTAssertEqual(RotatingAuthServer.refreshCalls, 1)
        XCTAssertEqual(vault.load()?.refreshToken, "refresh-1")

        _ = try await client.conversations(cursor: nil)
        XCTAssertEqual(RotatingAuthServer.refreshCalls, 2)
        XCTAssertEqual(vault.load()?.refreshToken, "refresh-2")
    }

    func testProactiveTimeoutKeepsUsingAValidAccessToken() async throws {
        let nearlyExpired = accessToken(expiringIn: 40)
        RotatingAuthServer.reset(currentAccess: nearlyExpired, firstRefreshFailure: .timeout)
        let (client, vault) = signedInClient(access: nearlyExpired)

        _ = try await client.conversations(cursor: nil)
        XCTAssertEqual(RotatingAuthServer.refreshCalls, 1)
        XCTAssertEqual(vault.load()?.accessToken, nearlyExpired)
    }

    func testRefreshBlockedByAnIntermediaryKeepsTheStoredSession() async throws {
        for code in [401, 403] {
            RotatingAuthServer.reset(firstRefreshFailure: .http(code, "<html>Blocked</html>"))
            let (client, vault) = signedInClient(access: "access-0-expired")
            do {
                _ = try await client.conversations(cursor: nil)
                XCTFail("should report the HTTP error")
            } catch {
                XCTAssertEqual(error as? APIError, .http(status: code, message: nil))
            }
            XCTAssertNotNil(vault.load()?.account)

            let relaunched = TeswirlerClient(vault: vault, http: SiteHTTP(protocolClasses: [RotatingAuthServer.self]))
            _ = try await relaunched.conversations(cursor: nil)
            XCTAssertEqual(vault.load()?.refreshToken, "refresh-2")
        }
    }

    /// Only an explicit rejection of the refresh itself ends the session.
    func testRejectedRefreshSignsOut() async {
        RotatingAuthServer.reset()
        let vault = SessionVault(store: MemorySecretStore(), site: .teswirler)
        vault.save(StoredSession(accessToken: accessToken(expiringIn: -10), refreshToken: "stolen-or-revoked",
                                 account: Account(site: .teswirler, userID: "me", username: "me", name: "Me")))
        let client = TeswirlerClient(vault: vault, http: SiteHTTP(protocolClasses: [RotatingAuthServer.self]))
        do {
            _ = try await client.conversations(cursor: nil)
            XCTFail("should need sign-in")
        } catch {
            XCTAssertEqual(error as? APIError, .signInRequired)
        }
        XCTAssertEqual(RotatingAuthServer.refreshCalls, 1, "a rejected proactive refresh ends the request")
        XCTAssertNil(vault.load(), "session cleared only after the server refused the refresh")
    }
}
