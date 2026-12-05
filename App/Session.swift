import AppKit
import DropsCore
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

    init(_ cookie: HTTPCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        expiry = cookie.expiresDate
        secure = cookie.isSecure
        httpOnly = cookie.isHTTPOnly
    }

    static func from(_ cookies: [HTTPCookie]) -> [Self] {
        cookies.filter { Bilibili.isBilibiliHost($0.domain) }.map(Self.init)
    }

    var httpCookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if secure { properties[.secure] = "TRUE" }
        if let expiry { properties[.expires] = expiry }
        if httpOnly == true {
            properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        return HTTPCookie(properties: properties)
    }

    static func fromRawHeader(_ rawHeader: String) -> [Self] {
        BilibiliSigning.parseCookieHeader(rawHeader).map { name, value in
            SessionCookie(name: name, value: value, domain: ".bilibili.com", path: "/", expiry: nil, secure: true, httpOnly: nil)
        }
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
        var names = Set<String>()
        return cookies.sorted { $0.domain.count > $1.domain.count }.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            let hostMatches = host == domain || (Bilibili.isBilibiliHost(domain) && host.hasSuffix("." + domain))
            return hostMatches &&
                cookie.path == "/" && cookie.expiry.map { $0 > Date() } != false &&
                names.insert(cookie.name).inserted
        }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}

actor CredentialStore {
    static let shared = CredentialStore()
    private var cache: [Int64: [SessionCookie]] = [:]

    init() {
        // The original app used the legacy login keychain, which can otherwise ask
        // to change its access list when the app identity changes.
        SecKeychainSetUserInteractionAllowed(false)
    }

    private func query(_ uid: Int64) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.miohalationm.bilidropwatch.session",
            kSecAttrAccount as String: String(uid)
        ]
    }

    func save(_ cookies: [SessionCookie], for uid: Int64) throws {
        let values = [kSecValueData as String: try JSONEncoder().encode(cookies)]
        let selector = query(uid)
        var status = SecItemUpdate(selector as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(selector.merging(values) { _, new in new } as CFDictionary, nil)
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
        guard status == errSecSuccess, let data = result as? Data else { throw CredentialError.unavailable }
        return try JSONDecoder().decode([SessionCookie].self, from: data)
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

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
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
