import SwiftUI
import Network

enum Accent {
    static let colors:[Color] = [.white,.mint,.cyan,.orange,.pink,.purple,.green,.yellow]
    static let names = ["Белый","Мятный","Голубой","Оранжевый","Розовый","Фиолетовый","Зелёный","Жёлтый"]
    static func color(_ i:Int) -> Color { colors.indices.contains(i) ? colors[i] : .white }
}

@main struct MangaLibApp:App {
    @UIApplicationDelegateAdaptor(LifeCycle.self) private var lifecycle
    @StateObject private var service = Service()
    @AppStorage("accent") private var accent = 0
    var body:some Scene {
        WindowGroup {
            Home().environmentObject(service).preferredColorScheme(.dark).tint(Accent.color(accent))
        }
    }
}

struct Home:View {
    @EnvironmentObject var api:Service
    @Environment(\.scenePhase) var phase
    @AppStorage("privateReading") var incognito = false
    @State private var started = false
    @State private var lastChecked = Date.distantPast
    func resumePending() {
        guard Privacy.autoSync, OfflineSync.shared.entries.contains(where:{$0.owner == api.owner}) else { return }
        if api.user != nil { Task { await OfflineSync.shared.drain(api) } }
        else if api.hasLogin && !api.busy { api.perform { try await api.restore() } }
    }
    func refresh() {
        resumePending()
        LifeCycle.plan()
        guard Date().timeIntervalSince(lastChecked) > 900 else { return }
        lastChecked = Date()
        Task { await Following.shared.check() }
    }
    var body:some View {
        TabView {
            NavigationStack { Discover() }.tabItem { Label("Главная",systemImage:"house.fill") }
            NavigationStack { LibraryView() }.tabItem { Label("Библиотека",systemImage:"books.vertical.fill") }
            NavigationStack { CatalogSearch() }.tabItem { Label("Поиск",systemImage:"magnifyingglass") }
            NavigationStack { HistoryView() }.tabItem { Label("История",systemImage:"clock.fill") }
            NavigationStack { SettingsView() }.tabItem { Label("Настройки",systemImage:"gearshape.fill") }
        }
        .onAppear {
            guard !started else { return }
            started = true
            if api.hasLogin {
                api.perform {
                    do { try await api.restore() }
                    catch { api.warning = "Не удалось обновить профиль. Попробуйте ещё раз в настройках." }
                }
            }
            refresh()
        }
        .task {
            let connectivity = AsyncStream<Bool> { stream in
                let monitor = NWPathMonitor()
                monitor.pathUpdateHandler = { path in stream.yield(path.status == .satisfied) }
                stream.onTermination = { _ in monitor.cancel() }
                monitor.start(queue:DispatchQueue(label:"MangaLib.Network"))
            }
            for await available in connectivity where available { resumePending() }
        }
        .onChange(of:phase) { _,state in
            if state == .active { refresh() }
            if state == .background { LifeCycle.plan() }
        }
        .onChange(of:incognito) { _,_ in
            LifeCycle.plan()
            Task { await PageBytes.shared.releaseMemory() }
        }
        .alert("MangaLib",isPresented:Binding(get:{api.issue != nil},set:{if !$0 {api.issue = nil}})) {
            Button("Закрыть") { api.issue = nil }
        } message: { Text(api.issue ?? "") }
    }
}

struct SignIn:View {
    @EnvironmentObject var api:Service
    @State private var flow:Login?
    var body:some View {
        Button {
            if api.hasLogin { api.perform { try await api.restore() } }
            else { flow = Login() }
        } label: {
            Label(api.hasLogin ? "Повторить подключение" : "Войти через LibSocial",systemImage:"person.crop.circle")
        }.disabled(api.busy)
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
    }
}

struct Poster:View {
    let book:Book
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Color.white.opacity(0.06).aspectRatio(0.7,contentMode:.fit)
                .overlay { BookCover(url:book.cover) }.clipShape(RoundedRectangle(cornerRadius:12))
            Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2,reservesSpace:true)
                .multilineTextAlignment(.leading).foregroundStyle(.white)
        }.contentShape(Rectangle())
    }
}
struct BookLine:View {
    let book:Book
    var detail:String = ""
    var body:some View {
        HStack(spacing:13) {
            BookCover(url:book.cover).frame(width:50,height:71).clipShape(RoundedRectangle(cornerRadius:8))
            VStack(alignment:.leading,spacing:6) {
                Text(book.title).font(.headline).lineLimit(2).foregroundStyle(.white)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer()
            Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
        }.contentShape(Rectangle()).multilineTextAlignment(.leading)
    }
}

extension Service {
    func catalog(_ q:[String:String]) async throws -> [Book] {
        let response = try await request("/manga",query:q.merging(["site_id[]":"1"]){a,_ in a},auth:false)
        return (response["data"] as? [Object] ?? []).compactMap{ Book(["media":$0]) }
    }
    func feed(_ source:Int) async throws -> [Book] {
        if source == 0 {
            let response = try await request("/media/top-views",query:["time":"month"],auth:false)
            let groups = (response["data"] as? Object)?["items"] as? [String:[Object]] ?? [:]
            var seen = Set<String>()
            return ["3","2","1"].flatMap{groups[$0] ?? []}.compactMap(Book.init).filter{seen.insert($0.id).inserted}
        }
        if source == 2 {
            let response = try await request("/latest-updates",query:["page":"1"],auth:false)
            return (response["data"] as? [Object] ?? []).compactMap{ Book(["media":$0]) }
        }
        return try await catalog(["page":"1","sort_by":source == 1 ? "created_at" : "views","sort_type":"desc"])
    }
}

struct Discover:View {
    @EnvironmentObject var api:Service
    @AppStorage("privateReading") var incognito = false
    @State private var selected:Book?
    @State private var shelves:[Int:[Book]] = [:]
    @State private var recent:Visit?
    @State private var revision = 0
    let headings = ["Топ месяца","Новинки","Свежие главы","Популярное"]
    func refreshVisit() { recent = incognito ? nil : Visit.list(api.owner).first }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:25) {
                if api.user == nil {
                    VStack(alignment:.leading,spacing:10) {
                        if api.busy { ProgressView() } else { SignIn().font(.headline) }
                        Text(api.warning ?? "Войдите, чтобы синхронизировать библиотеку и прогресс с сайтом.").font(.subheadline).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,alignment:.leading).padding().background(.thinMaterial,in:RoundedRectangle(cornerRadius:18)).padding(.horizontal)
                }
                if incognito { Label("Приватное чтение",systemImage:"eye.slash.fill").foregroundStyle(.secondary).padding(.horizontal) }
                else if let visit = recent {
                    VStack(alignment:.leading,spacing:12) {
                        Text("Продолжить чтение").font(.title2.bold())
                        Button { selected = visit.book } label: {
                            BookLine(book:visit.book,detail:"Глава \(visit.edition.num) · стр. \(visit.page)")
                        }.buttonStyle(.plain)
                    }.padding(.horizontal)
                }
                ForEach(headings.indices,id:\.self) { i in
                    VStack(alignment:.leading,spacing:12) {
                        Text(headings[i]).font(.title2.bold()).padding(.horizontal)
                        if let row = shelves[i] {
                            if row.isEmpty { Button("Не удалось загрузить. Повторить") { revision += 1 }.padding(.horizontal) }
                            else {
                                ScrollView(.horizontal) {
                                    LazyHStack(alignment:.top,spacing:12) {
                                        ForEach(row) { book in
                                            Button { selected = book } label: { Poster(book:book).frame(width:124) }.buttonStyle(.plain)
                                        }
                                    }.padding(.horizontal)
                                }.scrollIndicators(.hidden)
                            }
                        } else { ProgressView().frame(maxWidth:.infinity,minHeight:140) }
                    }
                    .task(id:revision) {
                        let result = try? await api.feed(i)
                        if !Task.isCancelled { shelves[i] = result ?? [] }
                    }
                }
            }.padding(.vertical,14)
        }.background(Color.black).navigationTitle("Главная")
        .toolbar { NavigationLink { OfflineView() } label: { Image(systemName:"arrow.down.circle") }.accessibilityLabel("Загрузки") }
        .refreshable { revision += 1; refreshVisit() }
        .onAppear { refreshVisit() }.onChange(of:api.user) { _,_ in refreshVisit() }
        .onChange(of:incognito) { _,_ in refreshVisit() }
        .sheet(item:$selected,onDismiss:refreshVisit) { Contents(book:$0) }
    }
}

struct CatalogSearch:View {
    @EnvironmentObject var api:Service
    @AppStorage("searchList") var rows = false
    @State private var query = ""
    @State private var entries:[Book] = []
    @State private var selected:Book?
    @State private var searching = false
    @State private var errorText:String?
    @State private var suggested:String?
    @State private var retry = 0
    var phrase:String { query.split(whereSeparator:\.isWhitespace).joined(separator:" ") }
    var body:some View {
        ScrollView {
            if let suggested { Text("Похожие результаты по запросу «\(suggested)»").font(.footnote).foregroundStyle(.secondary).padding(.top) }
            LazyVGrid(columns:rows ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum:103,maximum:165),spacing:12)],alignment:.leading,spacing:18) {
                ForEach(entries) { book in
                    Button { selected = book } label: {
                        if rows { BookLine(book:book) }
                        else { Poster(book:book) }
                    }.buttonStyle(.plain)
                }
            }.padding()
        }.scrollDismissesKeyboard(.immediately)
        .overlay {
            if phrase.isEmpty { ContentUnavailableView("Поиск по MangaLib",systemImage:"magnifyingglass",description:Text("Введите часть названия на русском или английском")) }
            else if searching { ProgressView() }
            else if let errorText {
                ContentUnavailableView { Label("Поиск недоступен",systemImage:"wifi.exclamationmark") } description: { Text(errorText) } actions: { Button("Повторить") { retry += 1 } }
            }
            else if entries.isEmpty { ContentUnavailableView.search(text:phrase) }
        }
        .navigationTitle("Поиск").background(Color.black)
        .searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),prompt:"Название или его часть")
        .toolbar {
            Button { rows.toggle() } label: { Image(systemName:rows ? "square.grid.3x3" : "list.bullet") }.accessibilityLabel("Вид результатов")
        }
        .task(id:"\(retry).\(phrase)") {
            let term = phrase
            searching = !term.isEmpty
            errorText = nil
            entries = []
            suggested = nil
            guard !term.isEmpty else { return }
            do {
                try await Task.sleep(for:.milliseconds(280))
                var answer = try await api.catalog(["q":term])
                var hint:String?
                if answer.isEmpty && term.count >= 4 {
                    let parts = term.split(separator:" ")
                    let shorter = parts.count > 1 ? parts.dropLast().joined(separator:" ") : String(term.dropLast())
                    try Task.checkCancellation()
                    answer = try await api.catalog(["q":shorter])
                    if !answer.isEmpty { hint = shorter }
                }
                try Task.checkCancellation()
                guard term == phrase else { return }
                entries = answer
                suggested = hint
            } catch {
                guard !Task.isCancelled, term == phrase else { return }
                errorText = error.localizedDescription
            }
            searching = false
        }
        .sheet(item:$selected) { Contents(book:$0) }
    }
}
