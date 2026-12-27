import SwiftUI
import CryptoKit
import Security
import WebKit

typealias Object = [String: Any]
func number(_ value: Any?) -> Int? {
    if let n = value as? Int { return n }
    return (value as? String).flatMap(Int.init)
}
struct Problem: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}
struct Session: Codable {
    let access: String
    let refresh: String?
    static var key: Object {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "MangaLib",
         kSecAttrAccount as String: "LibSocial-v1"]
    }
    static func restore() -> Session? {
        var query = key
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func save() throws {
        let changes: Object = [kSecValueData as String: try JSONEncoder().encode(self),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(Self.key as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(Self.key.merging(changes) { _, b in b } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem("Keychain \(status). Сеанс действует до закрытия приложения.") }
    }
}

struct Login: Identifiable {
    static let redirect = LoginRoute.redirect
    static let client = "1"
    let id = UUID()
    let secret = UUID().uuidString + UUID().uuidString
    var url: URL {
        let hash = Data(SHA256.hash(data: Data(secret.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let fields = ["response_type":"code", "client_id":Self.client, "redirect_uri":Self.redirect,
                      "scope":"", "state":id.uuidString, "code_challenge":hash, "code_challenge_method":"S256", "iframe":"false"]
        return URL(string:"https://auth.lib.social/auth/oauth/authorize")!.appending(queryItems: fields.map { URLQueryItem(name:$0.key,value:$0.value) })
    }
}
@MainActor
private final class LoginBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    private let flow: Login
    private var route: LoginRoute
    private var done = false
    private var started = false
    private var current: WKNavigation?
    private var lastURL: URL?
    private let finish: (Result<String,Problem>) -> Void
    @Published var notice: String?
    @Published var loading = true

    init(flow: Login, finish: @escaping (Result<String,Problem>) -> Void) {
        self.flow = flow
        self.finish = finish
        route = LoginRoute(state: flow.id.uuidString)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.upgradeKnownHostsToHTTPS = true
        if #available(iOS 18.2, *) {
            config.defaultWebpagePreferences.preferredHTTPSNavigationPolicy = .errorOnFailure
        }
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    func begin() {
        guard !started else { return }
        started = true
        authorize()
    }

    // Reuse the same isolated data store and the original PKCE / state pair.
    private func authorize() {
        var request = URLRequest(url: flow.url)
        request.setValue("https://mangalib.org/", forHTTPHeaderField: "Referer")
        load(request)
    }

    func resume() {
        guard !done else { return }
        route.manualRetry()
        web.stopLoading()
        authorize()
    }

    private func load(_ request: URLRequest) {
        guard !done else { return }
        notice = nil
        loading = true
        lastURL = request.url
        current = web.load(request)
    }

    private func complete(_ result: Result<String,Problem>) {
        guard !done else { return }
        done = true
        loading = false
        web.stopLoading()
        finish(result)
    }

    private func interrupt(_ message: String) {
        guard !done else { return }
        loading = false
        notice = message
    }

    private func blocked(_ url: URL?, code: Int) {
        if route.resumeAutomatically() {
            authorize()
        } else {
            interrupt("Защищённый переход не удался.\n" + route.diagnostic(url, code: code))
        }
    }

    // The delegate may receive a server redirect as a navigation action or
    // directly as an ATS failure. Both paths use the same bounded recovery.
    private func apply(_ decision: LoginRoute.Decision, url: URL) {
        guard !done else { return }
        switch decision {
        case .code(let code):
            complete(.success(code))
        case .invalid:
            complete(.failure(Problem("LibSocial не подтвердил вход. Начните заново.")))
        case .secure(let target):
            // Do not load a final callback into a page or disclose it to a server.
            switch route.decide(target) {
            case .allow:
                load(URLRequest(url: target))
            case .code(let code):
                complete(.success(code))
            default:
                complete(.failure(Problem("Проверьте вход в LibSocial и попробуйте ещё раз.")))
            }
        case .blocked:
            blocked(url, code: NSURLErrorAppTransportSecurityRequiresSecureConnection)
        case .allow:
            break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !done else { decisionHandler(.cancel); return }
        guard action.targetFrame?.isMainFrame != false, let url = action.request.url else {
            decisionHandler(.allow)
            return
        }
        lastURL = url
        let decision = route.decide(url, method: action.request.httpMethod ?? "GET")
        if decision == .allow {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
            apply(decision, url: url)
        }
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard !done, let url = webView.url else { return }
        route.note(url)
        lastURL = url
        guard url.scheme?.lowercased() == "https" else { return }
        let decision = route.decide(url)
        if decision != .allow { apply(decision, url: url) }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if !done, action.targetFrame == nil, let url = action.request.url {
            let decision = route.decide(url, method: action.request.httpMethod ?? "GET")
            if decision == .allow { load(action.request) }
            else { apply(decision, url: url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !done else { return }
        current = navigation
        loading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !done, current === navigation else { return }
        loading = false
        if let url = webView.url, url.scheme == "https" {
            let decision = route.decide(url)
            if decision != .allow { apply(decision, url: url) }
        }
    }

    private func failure(_ navigation: WKNavigation?, _ error: Error) {
        guard !done, current == nil || navigation == nil || current === navigation else { return }
        let e = error as NSError
        if (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled) ||
           (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        let url = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (e.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap { URL(string: $0) }
        let ats = e.domain == NSURLErrorDomain && e.code == NSURLErrorAppTransportSecurityRequiresSecureConnection
        if let url, url.scheme?.lowercased() == "https" || (ats && url.scheme?.lowercased() == "http") {
            let decision = route.decide(url)
            if decision != .allow {
                apply(decision, url: url)
                return
            }
        }
        if ats {
            blocked(url ?? lastURL, code: e.code)
        } else {
            interrupt("Страница входа недоступна.\n" + route.diagnostic(url ?? lastURL, code: e.code))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failure(navigation, error)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failure(navigation, error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        interrupt("Окно входа было перезапущено. Нажмите «Продолжить вход».")
    }
}

private struct LoginWebView: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct LoginPage: View {
    @StateObject private var browser: LoginBrowser
    init(flow: Login, finish: @escaping (Result<String,Problem>) -> Void) {
        _browser = StateObject(wrappedValue: LoginBrowser(flow: flow, finish: finish))
    }
    var body: some View {
        LoginWebView(web: browser.web)
            .overlay(alignment: .top) {
                if browser.loading { ProgressView().padding(10).background(.regularMaterial, in: Capsule()) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    if let message = browser.notice {
                        Text(message).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                    } else {
                        Text("Если после VK окно осталось открытым, продолжите вход здесь.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    Button("Продолжить вход") { browser.resume() }
                        .buttonStyle(.bordered).font(.subheadline.bold())
                }
                .padding(12).frame(maxWidth: .infinity).background(.bar)
            }
            .onAppear { browser.begin() }
    }
}

final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor final class Service: ObservableObject {
    @Published var user: Int?
    @Published var name = ""
    @Published var busy = false
    @Published var issue: String?
    @Published var warning: String?
    @Published var folders = [0:"Все папки"]
    @Published var folder = 0
    @Published var books: [Book] = []
    @Published var more = false
    private var page = 0
    private var session = Session.restore()
    private let http = URLSession(configuration:.ephemeral, delegate: RedirectGuard(), delegateQueue:nil)
    func perform(_ job: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do { try await job() }
            catch { issue = error is Problem ? error.localizedDescription : "Ошибка соединения (\((error as NSError).code)). Обновите данные." }
        }
    }
    func logout() {
        let result = SecItemDelete(Session.key as CFDictionary)
        session = nil
        user = nil
        name = ""
        warning = nil
        folder = 0
        books = []
        more = false
        folders = [0:"Все папки"]
        if result != errSecSuccess && result != errSecItemNotFound { issue = "Не удалось очистить Keychain (\(result))." }
    }
    func exchange(_ params: [String:String]) async throws {
        var fields = params
        fields["client_id"] = Login.client
        let result = try await request("/auth/oauth/token", body:fields, auth:false)
        let d = result["data"] as? Object ?? result
        guard let access = d["access_token"] as? String, !access.isEmpty else { throw Problem("LibSocial не вернул токен.") }
        let next = Session(access:access,refresh:d["refresh_token"] as? String ?? (fields["refresh_token"]))
        session = next
        do { try next.save(); warning = nil } catch { warning = error.localizedDescription }
    }
    func request(_ path: String, query: [String:String] = [:], body: Object? = nil, auth: Bool = true, retry: Bool = true) async throws -> Object {
        guard let base = URL(string:"https://api.cdnlibs.org/api"+path), base.host == "api.cdnlibs.org" else { throw Problem("Неверный адрес запроса.") }
        var r = URLRequest(url:query.isEmpty ? base : base.appending(queryItems:query.map{URLQueryItem(name:$0.key,value:$0.value)}),cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:22)
        r.allHTTPHeaderFields = ["Accept":"application/json","Site-Id":"1","Referer":"https://mangalib.org/","Origin":"https://mangalib.org"]
        if auth {
            guard let s = session else { throw Problem("Нужно войти снова.") }
            r.setValue("Bearer "+s.access, forHTTPHeaderField:"Authorization")
        }
        if let body {
            r.httpMethod = "POST"
            r.httpBody = try JSONSerialization.data(withJSONObject:body)
            r.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        let (bytes,response) = try await http.data(for:r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && auth && retry, let token = session?.refresh {
            try await exchange(["grant_type":"refresh_token","refresh_token":token,"scope":""])
            return try await request(path,query:query,body:body,auth:true,retry:false)
        }
        let stage: String
        switch path {
        case "/auth/oauth/token": stage = "Получение сессии"
        case "/auth/me": stage = "Профиль"
        case "/bookmarks": stage = body == nil ? "Библиотека" : "Сохранение"
        default: stage = path.hasPrefix("/bookmarks/folder/") ? "Папки" : "Чтение"
        }
        guard (200...299).contains(status) else { throw Problem("\(stage) · HTTP \(status). " + ([400,401].contains(status) ? "Войдите заново." : "Обновите данные и проверьте соединение.")) }
        guard let result = (try? JSONSerialization.jsonObject(with:bytes)) as? Object else { throw Problem("\(stage) · неожиданный ответ. Проверьте данные на сайте.") }
        return result
    }
    func restore() async throws {
        guard session != nil else { return }
        let response = try await request("/auth/me")
        guard let d = response["data"] as? Object, let id = number(d["id"]) else { throw Problem("Не удалось подтвердить профиль.") }
        user = id
        name = d["username"] as? String ?? "Профиль \(id)"
        try await reload()
    }
    func reload() async throws {
        guard let user else { return }
        let response = try await request("/bookmarks/folder/\(user)")
        var map = [0:"Все папки"]
        for row in response["data"] as? [Object] ?? [] {
            let sites = (row["site_ids"] as? [Any] ?? []).compactMap(number)
            if let id = number(row["id"]), sites.isEmpty || sites.contains(1) { map[id] = row["name"] as? String ?? "Папка \(id)" }
        }
        folders = map
        try await load(map[folder] == nil ? 0 : folder)
    }
    func load(_ selected: Int, append: Bool = false) async throws {
        guard let user else { return }
        let p = append ? page+1 : 1
        let result = try await request("/bookmarks",query:["user_id":String(user),"page":String(p),"status":String(selected),"sort_by":"updated_at","sort_type":"desc"])
        guard let rows = result["data"] as? [Object] else { throw Problem("Изменился формат библиотеки.") }
        var list = append ? books : []
        let incoming = rows.compactMap(Book.init)
        if !rows.isEmpty && incoming.isEmpty { throw Problem("Не удалось прочитать тайтлы.") }
        for book in incoming where !list.contains(where:{$0.id == book.id}) { list.append(book) }
        folder = selected
        page = p
        books = list
        more = !rows.isEmpty && (result["links"] as? Object)?["next"] is String
    }
}
