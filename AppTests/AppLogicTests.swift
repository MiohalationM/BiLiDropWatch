import DropsCore
import Foundation
import XCTest

final class AppLogicTests: XCTestCase {
    private func makeHTTPCookie(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresDate: Date? = nil,
        secure: Bool = true,
        httpOnly: Bool = false
    ) -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path
        ]
        if secure { properties[.secure] = "TRUE" }
        if let expiresDate { properties[.expires] = expiresDate }
        if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: properties)!
    }

    // MARK: - SessionCookie

    func testFromRawHeaderStripsControlCharsDedupsCaseInsensitivelyAndSetsHttpOnlyForSessdata() throws {
        let raw = [
            "sessdata=old_value",
            "SESSDATA=fresh_sess_123",
            "evil_cr=bad\rX-Inject: 1",
            "evil_lf=bad\nX-Inject: 2",
            "evil_nul=bad\0val",
            "bad\0name=val",
            "BILI_JCT=old_csrf",
            "bili_jct=fresh_csrf_456",
            "dedeuserid=998877",
            "ac_time_value=secret_refresh_token"
        ].joined(separator: "; ")

        let parsed = SessionCookie.fromRawHeader(raw)
        XCTAssertEqual(parsed.map(\.name), ["SESSDATA", "bili_jct", "DedeUserID", "ac_time_value"])

        let sessdata = try XCTUnwrap(parsed.first { $0.name == "SESSDATA" })
        XCTAssertEqual(sessdata.value, "fresh_sess_123")
        XCTAssertEqual(sessdata.httpOnly, true)
        XCTAssertEqual(sessdata.httpCookie?.isHTTPOnly, true)
        XCTAssertEqual(sessdata.httpCookie?.isSecure, true)

        let csrf = try XCTUnwrap(parsed.first { $0.name == "bili_jct" })
        XCTAssertEqual(csrf.value, "fresh_csrf_456")
        XCTAssertNil(csrf.httpOnly)
        XCTAssertEqual(csrf.httpCookie?.isHTTPOnly, false)

        let acTime = try XCTUnwrap(parsed.first { $0.name == "ac_time_value" })
        XCTAssertEqual(acTime.httpOnly, true)
        XCTAssertEqual(acTime.httpCookie?.isHTTPOnly, true)

        let header = SessionCookie.header(parsed)
        XCTAssertEqual(
            header,
            "SESSDATA=fresh_sess_123; bili_jct=fresh_csrf_456; DedeUserID=998877; ac_time_value=secret_refresh_token"
        )
        XCTAssertFalse(header.contains("\r"))
        XCTAssertFalse(header.contains("\n"))
        XCTAssertFalse(header.contains("\0"))
        XCTAssertFalse(header.contains("X-Inject"))

        // Legacy persisted SESSDATA with httpOnly == nil still produces an HttpOnly HTTPCookie for WKWebView.
        let legacyJSON = Data(#"[{"name":"SESSDATA","value":"legacy_tok","domain":".bilibili.com","path":"/","secure":true}]"#.utf8)
        let legacy = try JSONDecoder().decode([SessionCookie].self, from: legacyJSON)
        XCTAssertNil(legacy[0].httpOnly)
        XCTAssertEqual(legacy[0].httpCookie?.isHTTPOnly, true)
    }

    func testNormalizedCookieDomainAndWKCookieImportAcceptsSingleLeadingDotAndRejectsMalformed() {
        XCTAssertEqual(SessionCookie.normalizedCookieDomain(".bilibili.com"), "bilibili.com")
        XCTAssertEqual(SessionCookie.normalizedCookieDomain(".LIVE.BILIBILI.COM"), "live.bilibili.com")
        XCTAssertEqual(SessionCookie.normalizedCookieDomain("api.bilibili.com"), "api.bilibili.com")
        XCTAssertEqual(SessionCookie.normalizedCookieDomain("..bilibili.com"), ".bilibili.com")

        XCTAssertTrue(Bilibili.isBilibiliHost(SessionCookie.normalizedCookieDomain(".bilibili.com")))
        XCTAssertFalse(Bilibili.isBilibiliHost(SessionCookie.normalizedCookieDomain("..bilibili.com")))
        XCTAssertFalse(Bilibili.isBilibiliHost(SessionCookie.normalizedCookieDomain(".bilibili.com..")))

        let wkCookies = [
            makeHTTPCookie(name: "SESSDATA", value: "s1", domain: ".bilibili.com", httpOnly: true),
            makeHTTPCookie(name: "bili_jct", value: "j1", domain: ".bilibili.com"),
            makeHTTPCookie(name: "DedeUserID", value: "1001", domain: ".bilibili.com"),
            makeHTTPCookie(name: "api_cookie", value: "a1", domain: "api.bilibili.com"),
            makeHTTPCookie(name: "double_dot", value: "x", domain: "..bilibili.com"),
            makeHTTPCookie(name: "third_party", value: "x", domain: ".evil.com"),
            makeHTTPCookie(name: "lookalike", value: "x", domain: ".evilbilibili.com")
        ]

        let imported = SessionCookie.from(wkCookies)
        XCTAssertEqual(imported.map(\.name), ["SESSDATA", "bili_jct", "DedeUserID", "api_cookie"])
    }

    func testSessionCookieHeaderDomainFilteringExpiryAndMalformedRejection() throws {
        let future = Date().addingTimeInterval(3600)
        let past = Date().addingTimeInterval(-60)

        let cookies = SessionCookie.from([
            makeHTTPCookie(name: "SESSDATA", value: "root_sess", domain: ".bilibili.com", expiresDate: future, httpOnly: true),
            makeHTTPCookie(name: "shared", value: "root_val", domain: ".bilibili.com", expiresDate: future),
            makeHTTPCookie(name: "shared", value: "api_val", domain: "api.bilibili.com", expiresDate: future),
            makeHTTPCookie(name: "api_only", value: "only_api", domain: "api.bilibili.com", expiresDate: future),
            makeHTTPCookie(name: "expired_cookie", value: "old", domain: ".bilibili.com", expiresDate: past),
            makeHTTPCookie(name: "scoped_path", value: "nope", domain: ".bilibili.com", path: "/x/private", expiresDate: future)
        ])

        let apiHeader = SessionCookie.header(cookies, host: "api.bilibili.com")
        XCTAssertTrue(apiHeader.contains("SESSDATA=root_sess"))
        XCTAssertTrue(apiHeader.contains("shared=api_val"))
        XCTAssertFalse(apiHeader.contains("shared=root_val"))
        XCTAssertTrue(apiHeader.contains("api_only=only_api"))
        XCTAssertFalse(apiHeader.contains("expired_cookie="))
        XCTAssertFalse(apiHeader.contains("scoped_path="))

        let liveHeader = SessionCookie.header(cookies, host: "live.bilibili.com.")
        XCTAssertTrue(liveHeader.contains("SESSDATA=root_sess"))
        XCTAssertTrue(liveHeader.contains("shared=root_val"))
        XCTAssertFalse(liveHeader.contains("api_only="))

        XCTAssertEqual(SessionCookie.header(cookies, host: "api.bilibili.com.."), "")
        XCTAssertEqual(SessionCookie.header(cookies, host: ".api.bilibili.com"), "")
        XCTAssertEqual(SessionCookie.header(cookies, host: "evil.com"), "")

        for badDomain in ["..bilibili.com", ".bilibili.com..", "bilibili..com", ".evil.com"] {
            let payload = Data(#"[{"name":"SESSDATA","value":"x","domain":"\#(badDomain)","path":"/","secure":true}]"#.utf8)
            let decoded = try JSONDecoder().decode([SessionCookie].self, from: payload)
            XCTAssertEqual(SessionCookie.header(decoded), "", "Expected domain \(badDomain) to be filtered out")
        }
    }

    // MARK: - SiteView Subframe Policy

    @MainActor
    func testSiteViewSubframeURLPolicy() {
        let allowed = [
            "about:blank",
            "about:srcdoc",
            "blob:https://live.bilibili.com/1234",
            "data:image/png;base64,AAAA",
            "https://live.bilibili.com/blanc/23612045",
            "https://live.bilibili.com./blanc/23612045",
            "https://s1.hdslb.com/bfs/static/frame.html",
            "https://static.geetest.com/v4/frame",
            "https://t.gtimg.cn/captcha",
            "https://upos-sz.bilivideo.com/stream",
            "https://api.biliapi.net/x",
            "https://b23.tv/abc",
            "https://acg.tv/av1"
        ]
        for raw in allowed {
            XCTAssertTrue(SiteView.isAllowedSubframeURL(URL(string: raw)!), "Should allow subframe URL: \(raw)")
        }

        let blocked = [
            "http://live.bilibili.com/blanc/23612045",
            "https://evil.com/phish",
            "https://evilbilibili.com/phish",
            "https://bilibili.com@evil.com/phish",
            "https://..bilibili.com/blanc/23612045",
            "https://live.bilibili.com../blanc/23612045",
            "about:settings",
            "javascript:alert(1)",
            "file:///etc/passwd"
        ]
        for raw in blocked {
            XCTAssertFalse(SiteView.isAllowedSubframeURL(URL(string: raw)!), "Should block subframe URL: \(raw)")
        }
    }

    // MARK: - UpdateChecker

    @MainActor
    func testUpdateCheckerValidatedReleaseURL() {
        let validExact = "https://github.com/MiohalationM/BiLiDropWatch/releases/tag/v1.3.0"
        XCTAssertEqual(UpdateChecker.validatedReleaseURL(validExact).absoluteString, validExact)

        let validLowercase = "https://github.com/miohalationm/bilidropwatch/releases/tag/v1.3.0"
        XCTAssertEqual(UpdateChecker.validatedReleaseURL(validLowercase).absoluteString, validLowercase)

        let invalidURLs = [
            "http://github.com/MiohalationM/BiLiDropWatch/releases/tag/v1.3.0",
            "https://evil.com/MiohalationM/BiLiDropWatch/releases/tag/v1.3.0",
            "https://github.com.evil.com/MiohalationM/BiLiDropWatch/releases/tag/v1.3.0",
            "https://github.com/OtherUser/BiLiDropWatch/releases/tag/v1.3.0",
            "https://github.com/MiohalationM/BiLiDropWatch/releases/",
            "https://github.com/MiohalationM/BiLiDropWatch/releases/../../Other/Repo",
            "https://github.com/MiohalationM/BiLiDropWatch/releases/%2e%2e/%2e%2e/Other/Repo",
            "https://user@github.com/MiohalationM/BiLiDropWatch/releases/tag/v1.3.0",
            "https://github.com:444/MiohalationM/BiLiDropWatch/releases/tag/v1.3.0",
            "javascript:alert(1)",
            ""
        ]
        for raw in invalidURLs {
            XCTAssertEqual(
                UpdateChecker.validatedReleaseURL(raw),
                AppMetadata.releasesURL,
                "Expected invalid URL to fall back to AppMetadata.releasesURL: \(raw)"
            )
        }
    }

    @MainActor
    func testUpdateCheckerVersionNormalizationAndComparison() {
        XCTAssertEqual(UpdateChecker.normalizedVersion("v1.2.1"), "1.2.1")
        XCTAssertEqual(UpdateChecker.normalizedVersion("V2.0.0"), "2.0.0")
        XCTAssertEqual(UpdateChecker.normalizedVersion("  1.3.0 \n"), "1.3.0")

        XCTAssertTrue(UpdateChecker.isVersion("1.2.2", newerThan: "1.2.1"))
        XCTAssertTrue(UpdateChecker.isVersion("1.3.0", newerThan: "1.2.9"))
        XCTAssertTrue(UpdateChecker.isVersion("2.0.0", newerThan: "1.9.9"))
        XCTAssertTrue(UpdateChecker.isVersion("v1.2.1", newerThan: "1.2.1-beta.1"))
        XCTAssertTrue(UpdateChecker.isVersion("1.2.1-beta.2", newerThan: "1.2.1-beta.1"))

        XCTAssertFalse(UpdateChecker.isVersion("1.2.1", newerThan: "1.2.1"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.1+build.10", newerThan: "1.2.1"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.0", newerThan: "1.2.1"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.1-beta.1", newerThan: "1.2.1"))
    }
}
