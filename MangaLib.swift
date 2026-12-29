import SwiftUI

struct Book: Equatable,Identifiable, Codable {
    let id: String
    let title: String
    let cover: URL?
    var page: Int?
    var state:String?
    var kind:String?
    var score:String?
    var year:String?
    init?(_ row: Object) {
        guard let m = row["media"] as? Object, let slug = m["slug_url"] as? String,
              !slug.isEmpty, !slug.contains("/"), !slug.contains("?"), !slug.contains("#") else { return nil }
        id = slug
        title = m["rus_name"] as? String ?? m["name"] as? String ?? slug
        page = number(row["progress"])
        state = (m["status"] as? Object)?["label"] as? String
        kind = (m["type"] as? Object)?["label"] as? String
        year = m["releaseDateString"] as? String
        if let value = (m["rating"] as? Object)?["averageFormated"] as? String,(Double(value) ?? 0) > 0 { score = value }
        let covers = m["cover"] as? Object
        let url = covers?["default"] as? String ?? covers?["thumbnail"] as? String ?? ""
        cover = url.hasPrefix("https://") ? URL(string:url) : nil
    }
}
struct Mark: Equatable,Codable {
    let item: Int
    let status: Int
    let page: Int
    let updated: String?
}
struct Chapter {
    let title: String
    let order: Int
    let count: Int
}
@MainActor extension Service {
    func mark(_ book: Book) async throws -> Mark {
        let response = try await request("/manga/\(book.id)/bookmark")
        guard let data = response["data"] as? Object, let status = number(data["status"]) else {
            throw Problem("У тайтла ещё нет закладки MangaLib.")
        }
        let item = number(data["item_id"]) ?? 0
        let page = number(data["progress"]) ?? 0
        let mark = Mark(item:item,status:status,page:page,updated:data["updated_at"] as? String)
        if let user, !Privacy.isOn { Shelf.shared.remember(mark,book,user) }
        return mark
    }
    func create(_ book:Book, edition:Edition, page:Int, folder:Int) async throws -> Mark {
        guard let owner = user, folder > 0, folders[folder] != nil, page > 0, !Privacy.isOn else { throw Problem("Проверьте папку и аккаунт.") }
        let existing = try await request("/manga/\(book.id)/bookmark")
        guard existing["data"] is NSNull, owner == user else { throw Problem("Закладка уже существует или изменилась. Обновите карточку.") }
        let body:Object = ["media_type":"manga","media_slug":book.id,"bookmark":["item_id":edition.id,"status":folder,"progress":String(page)] as Object,"meta":["item_number":edition.order]]
        _ = try await request("/bookmarks",body:body)
        let result = try await mark(book)
        guard result.page == page, result.item == edition.id, result.status == folder else { throw Problem("Проверьте новую закладку на сайте.") }
        try? await load(self.folder)
        return result
    }
    func details(_ book: Book, item: Int) async throws -> Chapter {
        let path = "/manga/\(book.id)"
        let response = try await request(path+"/chapters")
        for row in response["data"] as? [Object] ?? [] {
            guard let versions = row["branches"] as? [Object],
                  let version = versions.first(where:{number($0["id"]) == item}),
                  let order = number(row["item_number"]), let volume = row["volume"], let chapter = row["number"] else { continue }
            var params = ["volume":"\(volume)","number":"\(chapter)"]
            if let branch = number(version["branch_id"]) { params["branch_id"] = String(branch) }
            let answer = try await request(path+"/chapter",query:params)
            guard let data = answer["data"] as? Object, number(data["id"]) == item,
                  (data["restricted_view"] as? Object)?["is_open"] as? Bool != false,
                  let pages = data["pages"] as? [Object], !pages.isEmpty else { throw Problem("Список страниц этого перевода недоступен.") }
            return Chapter(title:"Том \(volume) · Глава \(chapter)",order:order,count:pages.count)
        }
        throw Problem("Перевод не найден в оглавлении. Проверьте закладку на сайте.")
    }
    func update(_ book: Book, from old: Mark, chapter: Chapter, to page: Int, item: Int? = nil, valid: () -> Bool = { true }) async throws -> Mark {
        let target = item ?? old.item
        guard !Privacy.isOn, let user, (1...chapter.count).contains(page), page != old.page || target != old.item else { throw Problem("Проверьте страницу.") }
        let profile = try await request("/auth/me")
        guard number((profile["data"] as? Object)?["id"]) == user else { throw Problem("Изменился профиль. Войдите заново.") }
        let current = try await mark(book)
        guard valid() else { throw CancellationError() }
        guard self.user == user, current == old else { throw Problem("Закладка изменилась на сайте. Запись отменена. Нажмите «Обновить».") }
        let body: Object = ["media_type":"manga","media_slug":book.id,"bookmark":["item_id":target,"status":old.status,"progress":String(page)] as Object,"meta":["item_number":chapter.order]]
        _ = try await request("/bookmarks", body:body)
        let result = try await mark(book)
        guard result.page == page && result.status == old.status && result.item == target else { throw Problem("Сервер не подтвердил новую позицию. Проверьте сайт.") }
        return result
    }
}

struct Editor: View {
    let book: Book
    @EnvironmentObject var api: Service
    @Environment(\.dismiss) var dismiss
    @State private var original: Mark?
    @State private var chapter: Chapter?
    @State private var page = 1
    @State private var confirm = false
    @State private var saved = false
    func accept(_ mark: Mark) {
        original = mark
        page = mark.page
        if let index = api.books.firstIndex(where:{$0.id == book.id}) { api.books[index].page = page }
    }
    func fetch() {
        api.perform {
            saved = false
            original = nil
            let mark = try await api.mark(book)
            let current = try await api.details(book,item:mark.item)
            guard mark.page <= current.count else { throw Problem("Страница за пределами главы.") }
            chapter = current
            accept(mark)
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section { Text(book.title).font(.title2.bold())
                    if let url = URL(string:"https://mangalib.org/ru/manga/"+book.id) { WebLink("Открыть на сайте",destination:url) }
                }
                if api.busy { ProgressView("Проверяем данные…") }
                if let issue = api.issue { Text(issue).foregroundStyle(.orange) }
                if let mark = original, let info = chapter {
                    Section("На сайте") {
                        Text(info.title).bold()
                        LabeledContent("Страница",value:"\(mark.page) из \(info.count)")
                        LabeledContent("Папка",value:api.folders[mark.status] ?? String(mark.status))
                    }
                    Section("Новая позиция") {
                        Stepper("Страница \(page)",value:$page,in:1...info.count)
                        if info.count > 1 {
                            Slider(value:Binding(get:{Double(page)},set:{page = Int($0)}),in:1...Double(info.count),step:1)
                        }
                        AccentButton("Сохранить на MangaLib") { confirm = true }.disabled(page == mark.page)
                        if saved && page == mark.page { Label("Сервер подтвердил позицию",systemImage:"checkmark.circle.fill").foregroundStyle(.tint) }
                    }
                    .confirmationDialog("Изменить страницу с \(mark.page) на \(page)?",isPresented:$confirm,titleVisibility:.visible) {
                        Button("Сохранить страницу \(page)") {
                            let target = page
                            api.perform {
                                saved = false
                                original = nil
                                let fresh = try await api.update(book,from:mark,chapter:info,to:target)
                                accept(fresh)
                                saved = true
                            }
                        }
                    }
                }
                AccentButton("Обновить") { fetch() }
            }
            .disabled(api.busy).oledSurface().navigationTitle("Закладка").navigationBarTitleDisplayMode(.inline)
            .toolbar { AccentButton("Готово") { dismiss() }.disabled(api.busy) }
        }.interactiveDismissDisabled(api.busy).onAppear { fetch() }.onDisappear { api.issue = nil }
    }
}
