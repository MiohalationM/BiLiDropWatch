import AppKit
import DropsCore
import LocalAuthentication
import Security
import SwiftUI
import WebKit

struct SessionCookie: Codable, Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiry: Date?
    let secure: Bool
    let httpOnly: Bool?

    private static let canonicalCookieNames: [String: String] = [
        "sessdata": "SESSDATA",
        "bili_jct": "bili_jct",
        "dedeuserid": "DedeUserID",
        "dedeuserid__ckmd5": "DedeUserID__ckMd5",
        "live_buvid": "LIVE_BUVID",
        "buvid3": "buvid3",
        "buvid4": "buvid4",
        "b_nut": "b_nut",
        "sid": "sid"
    ]

    private static let sensitiveHTTPOnlyCookieNames: Set<String> = [
        "sessdata",
        "ac_time_value",
        "refresh_token"
    ]

    private static func isSensitiveHTTPOnlyCookie(_ name: String) -> Bool {
        sensitiveHTTPOnlyCookieNames.contains(name.lowercased())
    }

    private static func canonicalName(for name: String) -> String {
        canonicalCookieNames[name.lowercased()] ?? name
    }

    private static func isValidCookieName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.value > 0x20 && scalar.value < 0x7F && scalar != ";" && scalar != "="
        }
    }

    private static func isValidCookieValue(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && scalar != ";"
        }
    }

    static func normalizedCookieDomain(_ raw: String) -> String {
        let lower = raw.lowercased()
        return lower.hasPrefix(".") ? String(lower.dropFirst()) : lower
    }

    private static func normalizedHostName(_ raw: String) -> String? {
        let lower = raw.lowercased()
        let trimmed = lower.hasSuffix(".") ? String(lower.dropLast()) : lower
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("."),
              !trimmed.hasSuffix("."),
              !trimmed.contains("..") else {
            return nil
        }
        return trimmed
    }

    init(_ cookie: HTTPCookie) {
        name = Self.canonicalName(for: cookie.name)
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        expiry = cookie.expiresDate
        secure = cookie.isSecure
        httpOnly = cookie.isHTTPOnly || Self.isSensitiveHTTPOnlyCookie(cookie.name)
    }

    static func from(_ cookies: [HTTPCookie]) -> [Self] {
        cookies
            .filter {
                Bilibili.isBilibiliHost(normalizedCookieDomain($0.domain))
                    && isValidCookieName($0.name)
                    && isValidCookieValue($0.value)
            }
            .map(Self.init)
    }

    var httpCookie: HTTPCookie? {
        guard Self.isValidCookieName(name), Self.isValidCookieValue(value) else { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if secure { properties[.secure] = "TRUE" }
        if let expiry { properties[.expires] = expiry }
        if httpOnly ?? Self.isSensitiveHTTPOnlyCookie(name) {
            properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        return HTTPCookie(properties: properties)
    }

    static func fromRawHeader(_ rawHeader: String) -> [Self] {
        var order: [String] = []
        var byLowerName: [String: SessionCookie] = [:]
        for (rawName, rawValue) in BilibiliSigning.parseCookieHeader(rawHeader) {
            guard isValidCookieName(rawName), isValidCookieValue(rawValue) else { continue }
            let lower = rawName.lowercased()
            let normalizedName = canonicalName(for: rawName)
            let isSensitive = isSensitiveHTTPOnlyCookie(normalizedName)
            if byLowerName[lower] == nil {
                order.append(lower)
            }
            byLowerName[lower] = SessionCookie(
                name: normalizedName,
                value: rawValue,
                domain: ".bilibili.com",
                path: "/",
                expiry: nil,
                secure: true,
                httpOnly: isSensitive ? true : nil
            )
        }
        return order.compactMap { byLowerName[$0] }
    }

    private init(name: String, value: String, domain: String, path: String, expiry: Date?, secure: Bool, httpOnly: Bool?) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiry = expiry
        self.secure = secure
        self.httpOnly = httpOnly
    }

    static func header(_ cookies: [Self], host: String = "api.bilibili.com") -> String {
        guard let normalizedHost = normalizedHostName(host) else { return "" }
        let now = Date()
        var seenNames = Set<String>()
        return cookies
            .sorted { normalizedCookieDomain($0.domain).count > normalizedCookieDomain($1.domain).count }
            .compactMap { cookie -> String? in
                guard isValidCookieName(cookie.name), isValidCookieValue(cookie.value) else { return nil }
                guard let domain = normalizedHostName(normalizedCookieDomain(cookie.domain)),
                      Bilibili.isBilibiliHost(domain) else {
                    return nil
                }
                let hostMatches = normalizedHost == domain || normalizedHost.hasSuffix("." + domain)
                guard hostMatches,
                      cookie.path == "/",
                      cookie.expiry.map({ $0 > now }) != false else {
                    return nil
                }
                let lowerName = cookie.name.lowercased()
                guard seenNames.insert(lowerName).inserted else { return nil }
                let outputName = canonicalName(for: cookie.name)
                return "\(outputName)=\(cookie.value)"
            }
            .joined(separator: "; ")
    }
}

actor CredentialStore {
    static let shared = CredentialStore()
    private var cache: [Int64: [SessionCookie]] = [:]

    private func nonInteractiveContext() -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    private func query(_ uid: Int64) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.miohalationm.bilidropwatch.session",
            kSecAttrAccount as String: String(uid),
            kSecUseAuthenticationContext as String: nonInteractiveContext()
        ]
    }

    private func addAttributes(_ data: Data, for uid: Int64) -> [String: Any] {
        var attributes = query(uid)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecAttrSynchronizable as String] = kCFBooleanFalse as CFBoolean
        return attributes
    }

    func save(_ cookies: [SessionCookie], for uid: Int64) throws {
        let data = try JSONEncoder().encode(cookies)
        let values: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query(uid) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound || status == errSecInteractionNotAllowed || status == errSecAuthFailed {
            if status != errSecItemNotFound {
                _ = SecItemDelete(query(uid) as CFDictionary)
            }
            status = SecItemAdd(addAttributes(data, for: uid) as CFDictionary, nil)
            if status == errSecDuplicateItem {
                _ = SecItemDelete(query(uid) as CFDictionary)
                status = SecItemAdd(addAttributes(data, for: uid) as CFDictionary, nil)
            }
        }
        guard status == errSecSuccess else { throw CredentialError.unavailable }
        cache[uid] = cookies
    }

    func load(_ uid: Int64) throws -> [SessionCookie] {
        if let cached = cache[uid] { return cached }
        guard let cookies = try read(query(uid)) else { throw CredentialError.signInAgain }
        cache[uid] = cookies
        return cookies
    }

    private func read(_ query: [String: Any]) throws -> [SessionCookie]? {
        var selector = query
        selector[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(selector as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        if status == errSecInteractionNotAllowed || status == errSecAuthFailed || status == errSecDecode {
            throw CredentialError.signInAgain
        }
        guard status == errSecSuccess, let data = result as? Data else { throw CredentialError.unavailable }
        do {
            return try JSONDecoder().decode([SessionCookie].self, from: data)
        } catch {
            throw CredentialError.signInAgain
        }
    }

    func remove(_ uid: Int64) throws {
        let status = SecItemDelete(query(uid) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CocoaError(.fileWriteUnknown)
        }
        cache[uid] = nil
    }
}

enum CredentialError: LocalizedError {
    case signInAgain, unavailable

    var errorDescription: String? {
        switch self {
        case .signInAgain: "此版本无法静默读取旧登录态，请在 App 内重新扫码一次"
        case .unavailable: "当前无法使用本机钥匙串，请确认 App 的签名和钥匙串状态"
        }
    }
}

@MainActor
@Observable final class SiteView: NSObject, WKNavigationDelegate, WKUIDelegate {
    let view: WKWebView
    private let isPlayer: Bool
    private(set) var didFinish = false
    private(set) var loadFailed = false

    init(allowsAutoplay: Bool = false) {
        isPlayer = allowsAutoplay
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if allowsAutoplay {
            configuration.mediaTypesRequiringUserActionForPlayback = []
        }
        let initialFrame = allowsAutoplay ? NSRect(x: 0, y: 0, width: 840, height: 470) : .zero
        view = WKWebView(frame: initialFrame, configuration: configuration)
        if allowsAutoplay {
            view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        }
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
    }

    var cookies: WKHTTPCookieStore { view.configuration.websiteDataStore.httpCookieStore }

    func load(_ url: URL, cookies values: [SessionCookie]) async {
        for cookie in values.compactMap(\.httpCookie) {
            await cookies.setCookie(cookie)
        }
        if isPlayer {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !Task.isCancelled, ContinuousClock.now < deadline,
                  view.window == nil || view.bounds.width < 100 || view.bounds.height < 100 {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard !Task.isCancelled else { return }
        view.load(URLRequest(url: url))
    }

    func revealPlayer(roomID: String) async -> Bool {
        guard didFinish, view.url?.host == "live.bilibili.com" else { return false }
        let script = """
        const frame = Array.from(document.querySelectorAll('iframe')).find(item => {
            const url = new URL(item.src, document.baseURI);
            return url.hostname === 'live.bilibili.com' && url.pathname === '/blanc/' + roomID;
        });
        const player = frame || document.querySelector('video');
        if (!player) return false;
        player.scrollIntoView({ block: 'start', inline: 'nearest' });
        return true;
        """
        let result = try? await view.callAsyncJavaScript(script, arguments: ["roomID": roomID],
                                                         in: nil, contentWorld: .defaultClient)
        return result as? Bool ?? false
    }

    func videoReadiness() async -> Int? {
        guard didFinish, view.url?.host == "live.bilibili.com" else { return nil }
        let script = """
        const embedded = Array.from(document.querySelectorAll('iframe')).flatMap(frame => {
            try { return Array.from(frame.contentDocument?.querySelectorAll('video') || []); }
            catch (_) { return []; }
        });
        const videos = [...document.querySelectorAll('video'), ...embedded];
        return Math.max(-1, ...videos.map(item => item.readyState));
        """
        let result = try? await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient)
        return result as? Int
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinish = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { loadFailed = true }
    }

    private static let allowedSubframeDomains: [String] = [
        "bilibili.com",
        "bilivideo.com",
        "bilivideo.cn",
        "hdslb.com",
        "biliapi.net",
        "biliapi.com",
        "acg.tv",
        "b23.tv",
        "geetest.com",
        "gtimg.com",
        "gtimg.cn"
    ]

    static func isAllowedSubframeURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "about":
            let normalized = url.absoluteString.lowercased()
            return normalized == "about:blank" || normalized == "about:srcdoc"
        case "blob", "data":
            return true
        case "https":
            guard url.user == nil, url.password == nil, let rawHost = url.host else { return false }
            let lower = rawHost.lowercased()
            let host = lower.hasSuffix(".") ? String(lower.dropLast()) : lower
            guard !host.isEmpty, !host.hasPrefix("."), !host.hasSuffix("."), !host.contains("..") else { return false }
            return allowedSubframeDomains.contains { domain in
                host == domain || host.hasSuffix("." + domain)
            }
        default:
            return false
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == false {
            let allowed = action.request.url.map(Self.isAllowedSubframeURL) ?? false
            decisionHandler(allowed ? .allow : .cancel)
            return
        }
        let allowed = action.request.url.flatMap { Bilibili.officialURL($0.absoluteString) } != nil
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, let url = action.request.url, Bilibili.officialURL(url.absoluteString) != nil {
            webView.load(action.request)
        }
        return nil
    }
}

struct WebSurface: NSViewRepresentable {
    let site: SiteView
    func makeNSView(context: Context) -> WKWebView { site.view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

@MainActor @Observable
final class LoginFlow: NSObject, WKHTTPCookieStoreObserver {
    let site = SiteView()
    var status = "使用哔哩哔哩 App 扫码并确认登录"
    private var verification: Task<Void, Never>?
    private var completed = false
    private var changedWhileVerifying = false
    var onSuccess: ((Account, [SessionCookie]) async throws -> Void)?

    func start() {
        site.cookies.add(self)
        site.view.load(URLRequest(url: Bilibili.loginURL))
    }

    func cancel() {
        completed = true
        site.cookies.remove(self)
        verification?.cancel()
        verification = nil
        site.view.stopLoading()
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { check() }

    func check() {
        guard !completed else { return }
        if verification != nil {
            changedWhileVerifying = true
            return
        }
        verification = Task {
            defer {
                verification = nil
                if changedWhileVerifying && !completed {
                    changedWhileVerifying = false
                    check()
                }
            }
            let values = SessionCookie.from(await site.cookies.allCookies())
            let header = SessionCookie.header(values)
            guard !Task.isCancelled, header.split(separator: ";").contains(where: {
                $0.trimmingCharacters(in: .whitespaces).hasPrefix("SESSDATA=")
            }) else { return }
            status = "正在验证登录…"
            do {
                let account = try await Bilibili.account(cookie: header)
                guard !Task.isCancelled, !completed else { return }
                try await onSuccess?(account, values)
                completed = true
                site.cookies.remove(self)
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
            }
        }
    }
}
