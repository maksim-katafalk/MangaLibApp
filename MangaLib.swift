import SwiftUI

struct Book: Identifiable {
    let id: String
    let title: String
    let cover: URL?
    var page: Int?
    init?(_ row: Object) {
        guard let m = row["media"] as? Object, let slug = m["slug_url"] as? String,
              !slug.isEmpty, !slug.contains("/"), !slug.contains("?"), !slug.contains("#") else { return nil }
        id = slug
        title = m["rus_name"] as? String ?? m["name"] as? String ?? slug
        page = number(row["progress"])
        let covers = m["cover"] as? Object
        let url = covers?["thumbnail"] as? String ?? covers?["default"] as? String ?? ""
        cover = url.hasPrefix("https://") ? URL(string:url) : nil
    }
}
struct Mark: Equatable {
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
        guard let data = response["data"] as? Object, let status = number(data["status"]),
              let item = number(data["item_id"]), let page = number(data["progress"]), page > 0 else {
            throw Problem("Нет закладки с номером страницы. Сохраните страницу вручную на сайте и обновите.")
        }
        return Mark(item:item,status:status,page:page,updated:data["updated_at"] as? String)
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
    func update(_ book: Book, from old: Mark, chapter: Chapter, to page: Int, item: Int? = nil) async throws -> Mark {
        let target = item ?? old.item
        guard let user, (1...chapter.count).contains(page), page != old.page || target != old.item else { throw Problem("Проверьте страницу.") }
        let profile = try await request("/auth/me")
        guard number((profile["data"] as? Object)?["id"]) == user else { throw Problem("Изменился профиль. Войдите заново.") }
        let current = try await mark(book)
        guard current == old else { throw Problem("Закладка изменилась на сайте. Запись отменена. Нажмите «Обновить».") }
        let body: Object = ["media_type":"manga","media_slug":book.id,"bookmark":["item_id":target,"status":old.status,"progress":String(page)] as Object,"meta":["item_number":chapter.order]]
        _ = try await request("/bookmarks", body:body)
        let result = try await mark(book)
        guard result.page == page && result.status == old.status && result.item == target else { throw Problem("Сервер не подтвердил новую позицию. Проверьте сайт.") }
        return result
    }
}

@main struct MangaLibApp: App {
    @StateObject private var service = Service()
    var body: some Scene {
        WindowGroup {
            Home().environmentObject(service).preferredColorScheme(.dark).tint(.mint)
        }
    }
}
struct Home: View {
    @EnvironmentObject var api: Service
    @State private var searching = false
    @State private var flow: Login?
    @State private var book: Book?
    var body: some View {
        NavigationStack {
            Group {
                if let uid = api.user { library(uid) }
                else { welcome }
            }
            .disabled(api.busy)
            .overlay { if api.busy { ProgressView().padding(22).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18)) } }
            .navigationTitle(api.user == nil ? "" : "Библиотека")
            .toolbar {
                if api.user != nil {
                    ToolbarItem(placement:.topBarLeading) {
                        Button("Поиск", systemImage:"magnifyingglass") { searching = true }.disabled(api.busy)
                    }
                    ToolbarItem(placement:.topBarTrailing) {
                        Button("Обновить",systemImage:"arrow.clockwise") { api.perform { try await api.reload() } }.disabled(api.busy)
                    }
                }
            }
        }
        .onAppear { api.perform { try await api.restore() } }
        .sheet(item:$flow) { pending in
            NavigationStack {
                LoginPage(flow:pending) { result in
                    guard flow?.id == pending.id else { return }
                    flow = nil
                    api.perform {
                        let code = try result.get()
                        try await api.exchange(["grant_type":"authorization_code","redirect_uri":Login.redirect,"code":code,"code_verifier":pending.secret])
                        try await api.restore()
                    }
                }
                .navigationTitle("LibSocial").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Закрыть") { flow = nil } }
            }
        }
        .sheet(item:$book) { selected in Contents(book:selected).environmentObject(api) }
        .sheet(isPresented:$searching) { CatalogSearch().environmentObject(api) }
        .alert("MangaLib",isPresented:Binding(get:{api.issue != nil && book == nil},set:{if !$0 {api.issue = nil}})) {
            Button("Закрыть") { api.issue = nil }
        } message: { Text(api.issue ?? "") }
    }
    var welcome: some View {
        VStack(spacing:18) {
            Spacer()
            Image(systemName:"book.pages.fill").font(.system(size:62)).foregroundStyle(.mint)
            Text("MangaLib").font(.system(size:43,weight:.bold,design:.rounded))
            Text("Ваши закладки и прогресс чтения").foregroundStyle(.secondary)
            Spacer()
            Button { flow = Login() } label: {
                Label("Войти через LibSocial",systemImage:"person.crop.circle").font(.headline).frame(maxWidth:.infinity).padding(.vertical,9)
            }.buttonStyle(.borderedProminent).foregroundStyle(.black)
            if Session.restore() != nil {
                Button("Повторить подключение") { api.perform { try await api.restore() } }
                Button("Сбросить вход",role:.destructive) { api.logout() }
            }
            Text("MangaLib · 0.2.0 · сборка \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")").font(.footnote).foregroundStyle(.secondary)
        }.padding(24).frame(maxWidth:480)
    }
    func library(_ uid: Int) -> some View {
        List {
            Section {
                HStack {
                    Image(systemName:"person.crop.circle.fill").foregroundStyle(.mint).font(.largeTitle)
                    VStack(alignment:.leading) {
                        Text(api.name).bold()
                        Text("ID \(String(uid))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Выйти",role:.destructive) { api.logout() }.buttonStyle(.borderless)
                }
                if let message = api.warning { Text(message).foregroundStyle(.orange) }
                Menu {
                    ForEach(api.folders.keys.sorted(),id:\.self) { key in
                        Button(api.folders[key] ?? "") { api.perform { try await api.load(key) } }
                    }
                } label: { Label(api.folders[api.folder] ?? "Все папки",systemImage:"folder") }
            }
            Section("Сначала обновлённые") {
                if api.books.isEmpty && !api.busy { Text("В папке пока нет тайтлов").foregroundStyle(.secondary) }
                ForEach(api.books) { entry in
                    Button { book = entry } label: {
                        HStack(spacing:13) {
                            BookCover(url:entry.cover)
                                .frame(width:48,height:68).clipShape(RoundedRectangle(cornerRadius:8))
                            VStack(alignment:.leading,spacing:6) {
                                Text(entry.title).font(.headline).lineLimit(2).foregroundStyle(.white)
                                Text(entry.page.map{"Страница \($0)"} ?? "Открыть главы").font(.subheadline)
                            }
                            Spacer()
                            Image(systemName:"chevron.right").foregroundStyle(.secondary)
                        }
                    }
                }
                if api.more { Button("Показать ещё") { api.perform { try await api.load(api.folder,append:true) } } }
            }
        }.scrollContentBackground(.hidden).background(Color.black)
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
                    if let url = URL(string:"https://mangalib.org/ru/manga/"+book.id) { Link("Открыть на сайте",destination:url) }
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
                        Button("Сохранить на MangaLib") { confirm = true }.disabled(page == mark.page)
                        if saved && page == mark.page { Label("Сервер подтвердил позицию",systemImage:"checkmark.circle.fill").foregroundStyle(.mint) }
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
                Button("Обновить") { fetch() }
            }
            .disabled(api.busy).navigationTitle("Закладка").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() }.disabled(api.busy) }
        }.interactiveDismissDisabled(api.busy).onAppear { fetch() }.onDisappear { api.issue = nil }
    }
}
