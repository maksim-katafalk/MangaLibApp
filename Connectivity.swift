import Foundation

enum ConnectionNotice {
    static let offline = "Нет подключения к интернету"
    static let unreachable = "Не удаётся связаться с MangaLib"
    static func network(_ error:Error,online:Bool?) -> String? {
        guard let e = error as? URLError else { return nil }
        if e.code == .notConnectedToInternet || online == false { return offline }
        if e.code == .dataNotAllowed { return "Мобильные данные недоступны. Подключитесь к Wi-Fi." }
        if e.code == .timedOut { return "MangaLib не ответил вовремя" }
        return unreachable
    }
    static func http(_ status:Int) -> String? {
        switch status {
        case 401: return "Сессия истекла. Войдите в MangaLib снова."
        case 403: return "MangaLib ограничил доступ к этим данным."
        case 429: return "Слишком много запросов к MangaLib. Повторите позже."
        case 500...599: return "MangaLib временно недоступен (HTTP \(status))."
        default: return nil
        }
    }
}
#if CONNECTIVITY_TESTS
@main enum NetworkChecks {
    static func main() {
        precondition(ConnectionNotice.network(URLError(.notConnectedToInternet),online:true) == ConnectionNotice.offline)
        precondition(ConnectionNotice.network(URLError(.cannotConnectToHost),online:false) == ConnectionNotice.offline)
        precondition(ConnectionNotice.network(URLError(.cannotFindHost),online:true) == ConnectionNotice.unreachable)
        precondition(ConnectionNotice.network(URLError(.timedOut),online:true) != ConnectionNotice.offline)
        precondition(Set([401,403,429,503].compactMap(ConnectionNotice.http)).count == 4)
        precondition(ConnectionNotice.http(200) == nil)
        print("Connectivity checks passed")
    }
}
#endif
