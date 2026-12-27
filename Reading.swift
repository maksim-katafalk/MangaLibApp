import SwiftUI

struct ReadingStart:Identifiable {
    let id = UUID()
    let edition:Edition
    let spot:Spot
}

struct TitleInfo {
    let summary:String
    let badges:String
    let authors:String
    let genres:String
    static func text(_ node:Any?) -> String {
        if let plain = node as? String { return plain }
        guard let object = node as? Object else { return "" }
        if let text = object["text"] as? String { return text }
        return (object["content"] as? [Object] ?? []).map{self.text($0)}.joined(separator:object["type"] as? String == "doc" ? "\n" : "")
    }
    init(_ data:Object) {
        summary = Self.text(data["summary"])
        var parts = ["type","status"].compactMap{(data[$0] as? Object)?["label"] as? String}
        if let year = data["releaseDateString"] as? String, !year.isEmpty { parts.append(year) }
        if let rating = (data["rating"] as? Object)?["average"] as? String, rating != "0" { parts.append("★ "+rating) }
        if let age = (data["ageRestriction"] as? Object)?["label"] as? String { parts.append(age) }
        badges = parts.joined(separator:" · ")
        authors = (data["authors"] as? [Object] ?? []).compactMap{$0["name"] as? String}.joined(separator:", ")
        genres = (data["genres"] as? [Object] ?? []).compactMap{$0["name"] as? String}.joined(separator:" · ")
    }
}
struct Contents:View {
    let book:Book
    @EnvironmentObject var api:Service
    @Environment(\.dismiss) var dismiss
    @ObservedObject var shelf = Shelf.shared
    @ObservedObject var following = Following.shared
    @AppStorage("privateReading") var incognito = false
    @State private var list:[Edition] = []
    @State private var mark:Mark?
    @State private var local:Spot?
    @State private var reading:ReadingStart?
    @State private var editing = false
    @State private var filter = ""
    @State private var newest = false
    @State private var loading = true
    @State private var problem:String?
    @State private var version = 0
    @State private var loadedKey = ""
    @State private var details:TitleInfo?
    @State private var expanded = false
    @State private var fetching = Set<Int>()
    @State private var denied = false
    var key:String { "place.\(api.owner).\(book.id)" }
    var url:URL? { URL(string:"https://mangalib.org/ru/manga/"+book.id) }
    var choices:[Edition] {
        let data = filter.isEmpty ? list : list.filter{$0.num.hasPrefix(filter) || $0.team.localizedCaseInsensitiveContains(filter)}
        return newest ? Array(data.reversed()) : data
    }
    func reload() async {
        let id = api.user
        local = incognito ? nil : Spot.read(key)
        loading = true
        mark = nil
        problem = nil
        do {
            let response = try await api.request("/manga/\(book.id)/chapters",auth:id != nil && !incognito)
            let chapters = Edition.parse(response["data"] as? [Object] ?? [])
            var remote:Mark?
            if id != nil && !incognito { remote = try? await api.mark(book) }
            guard !Task.isCancelled, id == api.user else { return }
            mark = remote
            list = chapters
        } catch {
            if Task.isCancelled { return }
            problem = error.localizedDescription
        }
        loading = false
    }
    func start(_ entry:Edition,_ from:Spot? = nil) {
        let saved = incognito ? nil : Spot.read(key+".\(entry.id)")
        let remote = mark.flatMap{ $0.item == entry.id && $0.page > 0 ? Spot(entry.id,$0.page) : nil }
        let spot = from ?? remote ?? saved ?? Spot(entry.id,1)
        reading = ReadingStart(edition:entry,spot:spot)
    }
    func download(_ e:Edition) {
        let owner = api.owner
        guard !incognito, fetching.insert(e.id).inserted else { return }
        Task {
            defer { fetching.remove(e.id) }
            do {
                let pages = try await api.pages(book,e)
                guard api.owner == owner else { return }
                try shelf.add(owner,book,e,pages,mark:mark)
            } catch { problem = error.localizedDescription }
        }
    }
    var info:some View {
        Section {
            HStack(alignment:.top,spacing:16) {
                BookCover(url:book.cover).frame(width:91,height:130).clipShape(RoundedRectangle(cornerRadius:10))
                VStack(alignment:.leading,spacing:7) {
                    Text(book.title).font(.headline)
                    if let details {
                        Text(details.badges).font(.subheadline)
                        if !details.authors.isEmpty { Text(details.authors).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
            if let details {
                if !details.genres.isEmpty { Text(details.genres).font(.footnote).foregroundStyle(.secondary) }
                if !details.summary.isEmpty {
                    Button { expanded.toggle() } label: {
                        VStack(alignment:.leading,spacing:6) {
                            Text(details.summary).font(.subheadline).foregroundStyle(.white).lineLimit(expanded ? nil : 4)
                            Text(expanded ? "Свернуть" : "Описание целиком").font(.caption)
                        }.multilineTextAlignment(.leading)
                    }
                }
            }
            if let url { Link("Открыть на сайте",destination:url).font(.subheadline) }
        }
    }
    var positions:some View {
        Section {
            if let local, let e = list.first(where:{$0.id == local.item}) {
                Button { start(e,local) } label: { Label("На телефоне · гл. \(e.num) · стр. \(local.page)",systemImage:"iphone") }
            }
            if let mark, mark.page > 0, let e = list.first(where:{$0.id == mark.item}) {
                Button { start(e,Spot(e.id,mark.page)) } label: { Label("На сайте · гл. \(e.num) · стр. \(mark.page)",systemImage:"bookmark.fill") }
            } else if let first = list.first, local == nil {
                Button("Читать с начала") { start(first,Spot(first.id,1)) }
            }
            if incognito { Label("Приватное чтение",systemImage:"eye.slash").font(.footnote) }
            else if api.user == nil {
                SignIn()
                Text("Для синхронизации с сайтом войдите в аккаунт.").font(.footnote).foregroundStyle(.secondary)
            } else if mark == nil && !loading {
                Text("Нет доступной закладки. Чтобы начать синхронизацию, выберите папку через значок закладки в читалке.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    func row(_ e:Edition) -> some View {
        HStack(spacing:16) {
            Button { start(e) } label: {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text(e.title).foregroundStyle(.white)
                        Text(e.team).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if mark?.item == e.id { Image(systemName:"bookmark.fill") }
                }.frame(minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.borderless)
            if let job = shelf.entry(api.owner,e) {
                if job.complete { Image(systemName:"checkmark.circle.fill").foregroundStyle(.tint).accessibilityLabel("Загружено") }
                else if !job.failures.isEmpty { Button("Повторить") { shelf.retry(job) }.font(.caption).buttonStyle(.borderless).disabled(incognito) }
                else { Text("\(job.done.count)/\(job.leaves.count)").font(.caption) }
            } else if fetching.contains(e.id) { ProgressView() }
            else if !incognito {
                Button { download(e) } label: { Image(systemName:"arrow.down.circle").font(.title3).frame(width:38,height:44) }
                    .buttonStyle(.borderless).accessibilityLabel("Скачать главу \(e.num)")
            }
        }
    }
    var body:some View {
        NavigationStack {
            List {
                if filter.isEmpty { info; positions }
                if let msg = problem ?? api.issue { Text(msg).foregroundStyle(.orange) }
                if loading { ProgressView() }
                else if list.isEmpty { Button("Главы недоступны. Повторить") { version += 1 } }
                else {
                    Section {
                        ForEach(choices) { e in row(e) }
                    } header: {
                        Button(newest ? "Сначала новые ↓" : "Сначала первые ↑") { newest.toggle() }
                    }
                }
            }.scrollContentBackground(.hidden).background(Color.black)
            .searchable(text:$filter,prompt:"Номер главы или команда")
            .navigationTitle("О тайтле").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Закрыть") { dismiss() } }
                ToolbarItemGroup(placement:.topBarTrailing) {
                    if !incognito {
                        Button {
                            Task { denied = !(await following.toggle(book,api.owner,list)) }
                        } label: { Image(systemName:following.contains(book,api.owner) ? "bell.fill" : "bell") }
                        .disabled(list.isEmpty).accessibilityLabel("Следить за главами")
                    }
                    if let url { ShareLink(item:url,subject:Text(book.title)) }
                    Menu {
                        Button("Обновить") { version += 1 }
                        if !incognito, (mark?.page ?? 0) > 0 { Button("Изменить закладку") { editing = true } }
                    } label: { Image(systemName:"ellipsis.circle") }
                }
            }
        }
        .task(id:"\(version).\(api.user ?? 0)") {
            let ticket = "\(version).\(api.user ?? 0)"
            if loadedKey != ticket {
                await reload()
                if !Task.isCancelled { loadedKey = ticket }
            }
        }
        .task(id:version) {
            let fields = ["summary","authors","genres","rate","releaseDate"]
            if let response = try? await api.request("/manga/\(book.id)",auth:false,fields:fields),
               let data = response["data"] as? Object { details = TitleInfo(data) }
        }
        .alert("Нужен доступ к уведомлениям",isPresented:$denied) {
            Button("Настройки") { UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!) }
            Button("Закрыть",role:.cancel) {}
        }
        .sheet(isPresented:$editing,onDismiss:{version += 1}) { Editor(book:book) }
        .fullScreenCover(item:$reading,onDismiss:{local = incognito ? nil : Spot.read(key)}) { start in
            Reader(book:book,list:list,key:key,mark:$mark,start:start)
        }
    }
}

struct Reader:View {
    let book:Book
    let list:[Edition]
    let key:String
    @Binding var mark:Mark?
    let start:ReadingStart
    var offline = false
    @EnvironmentObject var api:Service
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    @AppStorage("reader.mode") private var mode = 0
    @AppStorage("privateReading") private var incognito = false
    @AppStorage("noAdvance") private var noAdvance = false
    @AppStorage("hideCredits") private var filter = false
    @StateObject private var writer = ProgressWriter()
    @State private var edition:Edition?
    @State private var leaves:[Leaf] = []
    @State private var spot = Spot(0,1)
    @State private var lastRead:Spot?
    @State private var ready = false
    @State private var bars = true
    @State private var jump = 0
    @State private var confirm = false
    @State private var requestTarget:Edition?
    @State private var draft:Double?
    @State private var hidden = Set<Int>()
    @State private var revealing = false
    @State private var loading = false
    @State private var adding = false
    @State private var problem:String?
    @State private var fetch:Task<Void,Never>?
    @State private var owner = 0
    @State private var offlineBaseline:Mark?
    @State private var alive = true
    var visible:[Leaf] { revealing || !filter ? leaves : leaves.filter{!hidden.contains($0.page)} }
    func persist() {
        guard !incognito, owner == api.owner, let p = lastRead, let e = edition, p.item == e.id else { return }
        p.write(key)
        Visit(book:book,edition:e,page:p.page,date:Date()).record(owner)
        if offline { Task { await OfflineSync.shared.drain(api) } }
        else { writer.flush(api,book,$mark) }
    }
    func change(_ place:Spot,_ loaded:Bool) {
        guard alive, edition?.id == place.item, let e = edition else { return }
        ready = loaded
        spot = place
        guard loaded, !incognito, owner == api.owner else { return }
        let moved = lastRead?.page != place.page
        lastRead = place
        guard moved else { return }
        place.write(key)
        Visit(book:book,edition:e,page:place.page,date:Date()).record(owner)
        if offline { OfflineSync.shared.record(owner,book,e,place,offlineBaseline,leaves.count) }
        else {
            OfflineSync.shared.forget(owner,book.id)
            if !adding { writer.offer(api,book,$mark,e,place,leaves.count) }
        }
    }
    func open(_ choice:Edition,_ from:Spot? = nil) {
        guard !loading, !adding else { return }
        persist()
        lastRead = nil
        edition = choice
        leaves = []
        hidden = []
        revealing = false
        ready = false
        draft = nil
        problem = nil
        let position = from ?? Spot(choice.id,1)
        loading = true
        fetch = Task {
            defer { loading = false }
            do {
                let pages:[Leaf]
                if let job = Shelf.shared.entry(owner,choice), job.complete { pages = job.local; offlineBaseline = job.baseline }
                else if offline { throw Problem("Эта глава не загружена.") }
                else { pages = try await api.pages(book,choice) }
                try Task.checkCancellation()
                guard owner == api.owner else { throw Problem("Профиль изменился. Откройте главу заново.") }
                spot = position
                leaves = pages
            } catch { problem = error.localizedDescription }
        }
    }
    func navigate(_ target:Edition) {
        if let current = edition, target.team != current.team && !(target.team.hasPrefix("Перевод #") && current.team.hasPrefix("Перевод #")) && (current.branch == nil || current.branch != target.branch) {
            requestTarget = target
        } else { open(target) }
    }
    func add(_ folder:Int,_ e:Edition) {
        guard ready, !incognito, !adding else { return }
        adding = true
        let page = spot.page
        Task {
            defer { adding = false }
            do {
                mark = try await api.create(book,edition:e,page:page,folder:folder)
                if let lastRead { writer.offer(api,book,$mark,e,lastRead,leaves.count) }
            } catch { problem = error.localizedDescription }
        }
    }
    var body:some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let e = edition, !leaves.isEmpty {
                PageCanvas(leaves:visible,mode:mode,start:spot,jump:jump,changed:change,tap:{bars.toggle()},next:{
                    if !noAdvance, edition?.id == e.id, requestTarget == nil, let next = e.neighbor(1,in:list) { navigate(next) }
                })
                .id("\(e.id)-\(mode)").ignoresSafeArea()
            }
            if loading { ProgressView().padding(20).background(.regularMaterial,in:Capsule()) }
            if leaves.isEmpty && !loading, let e = edition {
                VStack(spacing:18) {
                    Text(problem ?? "Нет страниц").multilineTextAlignment(.center)
                    Button("Повторить") { open(e,spot.item == e.id ? spot : nil) }
                }.padding()
            }
            if bars || leaves.isEmpty { controls }
        }
        .statusBarHidden(!bars)
        .onAppear { alive = true; if edition == nil { owner = api.owner; open(start.edition,start.spot) } }
        .task(id:leaves.first?.id) {
            if let first = leaves.first, !first.url.isFileURL {
                await PageBytes.warm(leaves,from:spot.page)
            }
        }
        .task(id:"\(leaves.first?.id ?? 0).\(filter)") {
            guard filter, !leaves.isEmpty else { hidden = []; return }
            let candidates = await PageBytes.credits(in:leaves)
            if !Task.isCancelled { hidden = candidates }
        }
        .onChange(of:phase) { _,state in if state != .active { persist() } }
        .onDisappear {
            alive = false
            fetch?.cancel()
            persist()
            if incognito { Task { await PageBytes.shared.releaseMemory() } }
        }
        .alert("Сохранить на MangaLib?",isPresented:$confirm) {
            Button("Сохранить") { if let e = edition, ready { writer.offer(api,book,$mark,e,spot,leaves.count,manual:true) } }
            Button("Отмена",role:.cancel) {}
        } message: { Text("\(edition?.title ?? "") · страница \(spot.page)\n\(edition?.team ?? "")") }
        .alert("Сменить перевод?",isPresented:Binding(get:{requestTarget != nil},set:{if !$0 {requestTarget = nil}}),presenting:requestTarget) { target in
            Button("Читать") { open(target) }
            Button("Отмена",role:.cancel) {}
        } message: { target in Text(target.team) }
    }
    var header:some View {
        HStack(spacing:15) {
            Button { dismiss() } label: { Image(systemName:"chevron.left").frame(width:32,height:42) }.accessibilityLabel("Главы")
            VStack(alignment:.leading,spacing:3) {
                Text(edition?.title ?? "").bold()
                Text(edition?.team ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Menu {
                Picker("Чтение",selection:$mode) {
                    Text("Лента").tag(0)
                    Text("Слева направо").tag(1)
                    Text("Справа налево").tag(2)
                }
                Toggle("Переход к следующей главе",isOn:Binding(get:{!noAdvance},set:{noAdvance = !$0}))
                Toggle("Скрывать рекламу · бета",isOn:$filter)
                if filter && !hidden.isEmpty { Toggle("Показать скрытые (\(hidden.count))",isOn:$revealing) }
            } label: { Image(systemName:"slider.horizontal.3") }
            if incognito { Image(systemName:"eye.slash.fill") }
            else if offline { Image(systemName:"arrow.down.circle.fill") }
            else if writer.working || adding { ProgressView() }
            else if let e = edition, let old = mark {
                let matches = old.item == e.id && old.page == spot.page
                Button { confirm = true } label: { Image(systemName:matches ? "bookmark.fill" : "bookmark") }
                    .accessibilityLabel("Сохранить на сайте").disabled(!ready || matches)
            } else if let e = edition, api.user != nil {
                Menu {
                    Section("Добавить в папку MangaLib") {
                        ForEach(api.folders.keys.filter{$0 > 0}.sorted(),id:\.self) { key in
                            Button(api.folders[key] ?? "Папка") { add(key,e) }
                        }
                        if api.folders.count < 2 { Text("Обновите библиотеку") }
                    }
                } label: { Image(systemName:"bookmark") }.disabled(!ready)
            }
        }.padding(.horizontal).padding(.vertical,8).background(.ultraThinMaterial)
    }
    func footer(_ e:Edition) -> some View {
        HStack(spacing:14) {
            let prev = e.neighbor(-1,in:list)
            let next = e.neighbor(1,in:list)
            Button { if let prev { navigate(prev) } } label: { Image(systemName:"backward.end.fill") }.disabled(prev == nil).accessibilityLabel("Предыдущая глава")
            if leaves.count > 1 {
                Slider(value:Binding(get:{draft ?? Double(spot.page)},set:{draft = $0}),in:1...Double(leaves.count),step:1,onEditingChanged:{ editing in
                    if !editing, let value = draft {
                        ready = false
                        spot = Spot(e.id,Int(value))
                        draft = nil
                        jump += 1
                    }
                })
            }
            Text("\(Int(draft ?? Double(spot.page))) / \(leaves.count)").font(.caption.monospacedDigit())
            Button { if let next { navigate(next) } } label: { Image(systemName:"forward.end.fill") }.disabled(next == nil).accessibilityLabel("Следующая глава")
        }.padding().background(.ultraThinMaterial).disabled(adding)
    }
    var controls:some View {
        VStack {
            header
            if !leaves.isEmpty, let note = problem ?? writer.note {
                Text(note).font(.footnote).padding(10).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)).padding(.horizontal)
            }
            Spacer()
            if filter, !hidden.isEmpty {
                Button(revealing ? "Скрыть снова" : "Скрыто страниц · \(hidden.count)   Показать") { revealing.toggle() }.font(.caption).buttonStyle(.bordered)
            }
            if let e = edition, !leaves.isEmpty { footer(e) }
        }
    }
}
