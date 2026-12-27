import SwiftUI

struct CatalogSearch:View {
    @EnvironmentObject var api:Service
    @Environment(\.dismiss) var dismiss
    @State private var query = ""
    @State private var entries:[Book] = []
    @State private var selected:Book?
    @State private var searched = false
    var body:some View {
        NavigationStack {
            List(entries) { book in
                Button { selected = book } label: {
                    HStack(spacing:14) {
                        BookCover(url:book.cover).frame(width:48,height:68).clipShape(RoundedRectangle(cornerRadius:7))
                        Text(book.title).foregroundStyle(.white).lineLimit(3)
                    }
                }
            }.scrollContentBackground(.hidden).background(Color.black)
            .overlay {
                if api.busy { ProgressView() }
                else if entries.isEmpty {
                    ContentUnavailableView(searched ? "Ничего не найдено" : "Поиск по MangaLib",systemImage:"magnifyingglass",description:Text(searched ? "Попробуйте другое название" : "Введите название и нажмите «Найти»"))
                }
            }
            .navigationTitle("Поиск")
            .searchable(text:$query,prompt:"Название манги")
            .onSubmit(of:.search) {
                let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                api.perform {
                    let result = try await api.request("/manga",query:["site_id[]":"1","q":text])
                    entries = (result["data"] as? [Object] ?? []).compactMap{ Book(["media":$0]) }
                    searched = true
                }
            }
            .toolbar { Button("Готово") { dismiss() }.disabled(api.busy) }
        }.interactiveDismissDisabled(api.busy)
        .sheet(item:$selected) { Contents(book:$0).environmentObject(api) }
        .alert("Поиск",isPresented:Binding(get:{api.issue != nil && selected == nil},set:{if !$0 { api.issue = nil }})) {
            Button("Закрыть") { api.issue = nil }
        } message: { Text(api.issue ?? "") }
    }
}

struct ReadingStart:Identifiable {
    let id = UUID()
    let edition:Edition
    let spot:Spot
}
struct Contents:View {
    let book:Book
    @EnvironmentObject var api:Service
    @Environment(\.dismiss) var dismiss
    @State private var list:[Edition] = []
    @State private var mark:Mark?
    @State private var local:Spot?
    @State private var reading:ReadingStart?
    @State private var editing = false
    @State private var filter = ""
    @State private var newest = false
    @State private var missing = false
    var key:String { "place.\(api.user ?? 0).\(book.id)" }
    var choices:[Edition] {
        let data = filter.isEmpty ? list : list.filter{$0.num.hasPrefix(filter) || $0.team.localizedCaseInsensitiveContains(filter)}
        return newest ? Array(data.reversed()) : data
    }
    func reload() {
        local = Spot.read(key)
        api.perform {
            let response = try await api.request("/manga/\(book.id)/chapters")
            list = Edition.parse(response["data"] as? [Object] ?? [])
            mark = try? await api.mark(book)
            missing = mark == nil
        }
    }
    func start(_ entry:Edition,_ from:Spot? = nil) {
        let spot = from ?? Spot.read(key+".\(entry.id)") ?? Spot(entry.id,1)
        reading = ReadingStart(edition:entry,spot:spot)
    }
    var body:some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing:16) {
                        BookCover(url:book.cover).frame(width:75,height:106).clipShape(RoundedRectangle(cornerRadius:10))
                        Text(book.title).font(.headline)
                    }
                    if let local, let e = list.first(where:{$0.id == local.item}) {
                        Button { start(e,local) } label: { Label("На телефоне · гл. \(e.num) · стр. \(local.page)",systemImage:"iphone") }
                    }
                    if let mark, let e = list.first(where:{$0.id == mark.item}) {
                        Button { start(e,Spot(e.id,mark.page)) } label: { Label("На сайте · гл. \(e.num) · стр. \(mark.page)",systemImage:"bookmark.fill") }
                    } else if let first = list.first, local == nil {
                        Button("Читать с начала") { start(first) }
                    }
                    if missing { Text("Нет доступной позиции с сайта. Место чтения сохранится на устройстве.").font(.footnote).foregroundStyle(.secondary) }
                    if let url = URL(string:"https://mangalib.org/ru/manga/"+book.id) { Link("Открыть на сайте",destination:url).font(.subheadline) }
                }
                if let msg = api.issue { Text(msg).foregroundStyle(.orange) }
                if api.busy { ProgressView() }
                else if list.isEmpty { Text("Главы недоступны") }
                else {
                    Section {
                        ForEach(choices) { e in
                            Button { start(e) } label: {
                                HStack {
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(e.title).foregroundStyle(.white)
                                        Text(e.team).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if mark?.item == e.id { Image(systemName:"bookmark.fill") }
                                    Image(systemName:"chevron.right").font(.caption)
                                }
                            }
                        }
                    } header: {
                        Button(newest ? "Сначала новые ↓" : "Сначала первые ↑") { newest.toggle() }
                    }
                }
            }.scrollContentBackground(.hidden).background(Color.black)
            .searchable(text:$filter,prompt:"Номер главы или команда")
            .navigationTitle("Главы").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Закрыть") { dismiss() }.disabled(api.busy) }
                ToolbarItem(placement:.primaryAction) {
                    Menu {
                        Button("Обновить") { reload() }
                        Button("Изменить закладку") { editing = true }
                    } label: { Image(systemName:"ellipsis.circle") }.disabled(api.busy)
                }
            }
        }
        .interactiveDismissDisabled(api.busy)
        .onAppear { if list.isEmpty { reload() } }
        .onDisappear { if reading == nil { api.issue = nil } }
        .sheet(isPresented:$editing,onDismiss:{reload()}) { Editor(book:book).environmentObject(api) }
        .fullScreenCover(item:$reading,onDismiss:{local = Spot.read(key); api.issue = nil}) { start in
            Reader(book:book,list:list,key:key,mark:$mark,start:start).environmentObject(api)
        }
    }
}

struct Reader:View {
    let book:Book
    let list:[Edition]
    let key:String
    @Binding var mark:Mark?
    let start:ReadingStart
    @EnvironmentObject var api:Service
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    @AppStorage("reader.mode") private var mode = 0
    @State private var edition:Edition?
    @State private var leaves:[Leaf] = []
    @State private var spot = Spot(0,1)
    @State private var lastRead:Spot?
    @State private var ready = false
    @State private var bars = true
    @State private var jump = 0
    @State private var confirm = false
    @State private var saved = false
    @State private var requestTarget:Edition?
    @State private var draft:Double?
    func persist() { lastRead?.write(key) }
    func open(_ choice:Edition,_ from:Spot? = nil) {
        guard !api.busy else { return }
        persist()
        lastRead = nil
        edition = choice
        leaves = []
        ready = false
        saved = false
        draft = nil
        let position = from ?? Spot.read(key+".\(choice.id)") ?? Spot(choice.id,1)
        api.perform {
            let answer = try await api.request("/manga/\(book.id)/chapter",query:choice.query)
            guard let d = answer["data"] as? Object, number(d["id"]) == choice.id,
                  (d["restricted_view"] as? Object)?["is_open"] as? Bool != false,
                  let pages = d["pages"] as? [Object], !pages.isEmpty else { throw Problem("Глава недоступна. Проверьте её на MangaLib.") }
            let parsed = pages.enumerated().compactMap { Leaf($0.element,index:$0.offset,item:choice.id) }
            guard parsed.count == pages.count else { throw Problem("Неизвестный формат страниц. Попробуйте другой перевод.") }
            spot = position
            leaves = parsed
        }
    }
    func navigate(_ target:Edition) {
        if target.team != edition?.team { requestTarget = target }
        else { open(target) }
    }
    func submit(_ e:Edition) {
        guard let old = mark, ready else { return }
        let target = spot.page
        let info = Chapter(title:e.title,order:e.order,count:leaves.count)
        api.perform {
            let value = try await api.update(book,from:old,chapter:info,to:target,item:e.id)
            mark = value
            if let i = api.books.firstIndex(where:{$0.id == book.id}) { api.books[i].page = target }
            saved = true
        }
    }
    var body:some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let e = edition, !leaves.isEmpty {
                PageCanvas(leaves:leaves,mode:mode,start:spot,jump:jump,changed:{ place,loaded in
                    guard edition?.id == place.item else { return }
                    if place.page != spot.page { saved = false }
                    ready = loaded
                    spot = place
                    if loaded { lastRead = place }
                },tap:{bars.toggle()})
                .id("\(e.id)-\(mode)").ignoresSafeArea()
            }
            if api.busy { ProgressView().padding(20).background(.regularMaterial,in:Capsule()) }
            if leaves.isEmpty && !api.busy, let e = edition {
                VStack(spacing:18) {
                    Text(api.issue ?? "Нет страниц").multilineTextAlignment(.center)
                    Button("Повторить") { open(e) }
                }.padding()
            }
            if bars || leaves.isEmpty { controls }
        }
        .statusBarHidden(!bars)
        .onAppear { if edition == nil { open(start.edition,start.spot) } }
        .onChange(of:phase) { _,state in if state != .active { persist() } }
        .onDisappear { persist() }
        .alert("Сохранить на MangaLib?",isPresented:$confirm) {
            Button("Сохранить") { if let e = edition { submit(e) } }
            Button("Отмена",role:.cancel) {}
        } message: { Text("\(edition?.title ?? "") · страница \(spot.page)\n\(edition?.team ?? "")") }
        .alert("Сменить перевод?",isPresented:Binding(get:{requestTarget != nil},set:{if !$0 {requestTarget = nil}}),presenting:requestTarget) { target in
            Button("Читать") { open(target) }
            Button("Отмена",role:.cancel) {}
        } message: { target in Text(target.team) }
        .alert("Закладка",isPresented:Binding(get:{saved || (api.issue != nil && !leaves.isEmpty)},set:{if !$0 {saved = false;api.issue = nil}})) {
            Button("Закрыть") { saved = false; api.issue = nil }
        } message: { Text(api.issue ?? "MangaLib подтвердил сохранение страницы.") }
    }
    var controls:some View {
        VStack {
            HStack(spacing:18) {
                Button { persist(); dismiss() } label: { Image(systemName:"chevron.left").frame(width:32,height:42) }.accessibilityLabel("Главы")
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
                } label: { Image(systemName:"rectangle.split.2x1") }
                if let e = edition, let old = mark {
                    Button { confirm = true } label: {
                        Image(systemName:old.item == e.id && old.page == spot.page ? "bookmark.fill" : "bookmark")
                    }.accessibilityLabel("Сохранить на сайте").disabled(!ready || (old.item == e.id && old.page == spot.page))
                }
            }.padding(.horizontal).padding(.vertical,8).background(.ultraThinMaterial)
            Spacer()
            if let e = edition, !leaves.isEmpty {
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
                }.padding().background(.ultraThinMaterial)
            }
        }.disabled(api.busy)
    }
}
