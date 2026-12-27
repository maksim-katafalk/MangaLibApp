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
    static let redirect = "https://mangalib.org/ru/front/auth/oauth/callback"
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
struct LoginPage: UIViewRepresentable {
    let flow: Login
    let finish: (Result<String,Problem>) -> Void
    func makeCoordinator() -> Handler { Handler(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame:.zero,configuration:config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        var request = URLRequest(url: flow.url)
        request.setValue("https://mangalib.org/", forHTTPHeaderField:"Referer")
        web.load(request)
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    @MainActor final class Handler: NSObject, WKNavigationDelegate, WKUIDelegate {
        let parent: LoginPage
        var done = false
        init(_ parent: LoginPage) { self.parent = parent }
        func end(_ result: Result<String,Problem>) {
            guard !done else { return }
            done = true
            parent.finish(result)
        }
        func handle(_ url: URL?) -> Bool {
            guard let url, var c = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return false }
            let items = c.queryItems ?? []
            c.query = nil
            c.fragment = nil
            guard c.string == Login.redirect else { return false }
            guard items.filter({$0.name == "state"}).map({$0.value}) == [parent.flow.id.uuidString],
                  let code = items.first(where: {$0.name == "code"})?.value, !code.isEmpty else {
                end(.failure(Problem("LibSocial не подтвердил вход. Повторите попытку.")))
                return true
            }
            end(.success(code))
            return true
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(handle(action.request.url) ? .cancel : .allow)
        }
        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            if handle(webView.url) { webView.stopLoading() }
        }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.targetFrame == nil && !handle(action.request.url) { webView.load(action.request) }
            return nil
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let e = error as NSError
            if !handle(e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) && e.code != NSURLErrorCancelled && e.code != 102 {
                end(.failure(Problem("Страница входа недоступна (\(e.code)).")))
            }
        }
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
        let stage = path.hasPrefix("/auth") ? "Вход" : (body == nil ? "Чтение" : "Сохранение")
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
