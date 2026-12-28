import SwiftUI

private struct ChapterBadge:View {
    let count:Int
    var body:some View {
        if count > 0 {
            Text(count > 99 ? "99+" : String(count)).font(.caption2.bold()).monospacedDigit()
                .foregroundStyle(.white).padding(.horizontal,5).frame(minWidth:20,minHeight:20)
                .background(Color(red:0.83,green:0.10,blue:0.16),in:Capsule())
                .overlay(Capsule().stroke(.black.opacity(0.35),lineWidth:1))
                .accessibilityLabel("Новых глав \(count)")
        }
    }
}

private struct ShelfTile:View {
    let book:Book
    let row:Bool
    let pinned:Bool
    let count:Int
    let offline:Int
    let editing:Bool
    let checked:Bool
    var cover:some View {
        Color.primary.opacity(0.08).aspectRatio(0.7,contentMode:.fit)
            .overlay { BookCover(url:book.cover) }.clipShape(RoundedRectangle(cornerRadius:row ? 8 : 12))
            .overlay(alignment:.topTrailing) { ChapterBadge(count:count).padding(4) }
            .overlay(alignment:.bottomLeading) {
                if pinned { Image(systemName:"pin.fill").foregroundStyle(.white).font(.caption2).padding(5).background(.black.opacity(0.8),in:Circle()).padding(4) }
            }
            .overlay {
                if editing {
                    RoundedRectangle(cornerRadius:10).fill(Color.black.opacity(checked ? 0.53 : 0.25))
                    Image(systemName:checked ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(.white).font(.title2).background(.black.opacity(0.6),in:Circle())
                }
            }
    }
    var details:some View {
        VStack(alignment:.leading,spacing:4) {
            Text(book.title).font(row ? .headline : .subheadline.weight(.semibold))
                .lineLimit(2,reservesSpace:!row).multilineTextAlignment(.leading)
            HStack(spacing:6) {
                if offline > 0 { Label("\(offline)",systemImage:"arrow.down.circle.fill").foregroundStyle(.tint).accessibilityLabel("Загружено глав \(offline)") }
                if let p = book.page,p > 0 { Text("Стр. \(p)").lineLimit(1) }
                else if row && offline == 0 { Text("Открыть главы") }
            }.font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        if row {
            HStack(spacing:13) {
                cover.frame(width:62)
                details
                if !editing { Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.tertiary) }
            }.contentShape(Rectangle())
        } else {
            VStack(alignment:.leading,spacing:8) { cover; details }.contentShape(Rectangle())
        }
    }
}

struct LibraryView:View {
    @EnvironmentObject private var api:Service
    @ObservedObject private var pending = OfflineSync.shared
    @ObservedObject private var shelf = Shelf.shared
    @ObservedObject private var following = Following.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("library.rows") private var rows = false
    @AppStorage("library.sort") private var sort = 0
    @AppStorage("privateReading") private var privacy = false
    @State private var downloaded = false
    @AppStorage("library.filter") private var filter = 0
    @State private var editing = false
    @State private var selection = Set<String>()
    @State private var pins = Set<String>()
    @State private var lastOpened = [String:Date]()
    @State private var selected:Book?
    @State private var openLocal:String?
    @State private var updates = false
    private var pinKey:String { "library.pins.\(api.owner)" }
    private var tracked:[Followed] { following.entries.filter{$0.owner == api.owner} }
    private var news:[String:Int] { Dictionary(tracked.map{($0.id,$0.count)},uniquingKeysWith:max) }
    private var available:[SavedChapter] { shelf.items.filter{$0.owner == api.owner && $0.complete} }
    private func localState() {
        pins = Set(UserDefaults.standard.stringArray(forKey:pinKey) ?? [])
        lastOpened = privacy ? [:] : Dictionary(Visit.list(api.owner).map{($0.id,$0.date)},uniquingKeysWith:max)
    }
    private func finish() { selection.removeAll(); editing = false }
    private func visible(_ files:[SavedChapter],_ counts:[String:Int]) -> [Book] {
        var seen = Set<String>()
        var books = downloaded ? files.map(\.book) : api.books
        if !downloaded && api.folder == 0 { books += tracked.map(\.book) + files.map(\.book) }
        books = books.filter { b in
            guard seen.insert(b.id).inserted else { return false }
            switch filter {
            case 1:return counts[b.id] != nil
            case 2:return (counts[b.id] ?? 0) > 0
            case 3:return pins.contains(b.id)
            case 4:return lastOpened[b.id] != nil || (b.page ?? 0) > 0
            default:return true
            }
        }
        return books.sorted { a,b in
            if pins.contains(a.id) != pins.contains(b.id) { return pins.contains(a.id) }
            switch sort {
            case 1: return (lastOpened[a.id] ?? .distantPast) > (lastOpened[b.id] ?? .distantPast)
            case 2: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case 3: return (counts[a.id] ?? 0) > (counts[b.id] ?? 0)
            default: return false
            }
        }
    }
    private func select(_ book:Book) {
        if editing {
            if !selection.insert(book.id).inserted { selection.remove(book.id) }
        } else if downloaded { openLocal = book.id }
        else { selected = book }
    }
    private func refresh() async {
        if api.user != nil && !downloaded && !api.busy {
            api.busy = true
            do { try await api.reload() } catch { api.warning = api.explain(error) }
            api.busy = false
        }
        if !downloaded { await following.check(manual:true) }
        localState()
    }
    private var options:some View {
        Menu {
            Button("Выбрать",systemImage:"checkmark.circle") { editing = true }
            Picker("Отображение",selection:$rows) {
                Label("Сетка",systemImage:"square.grid.2x2").tag(false)
                Label("Список",systemImage:"list.bullet").tag(true)
            }.pickerStyle(.inline)
            Menu {
                Picker("Сортировка",selection:$sort) {
                    Text(downloaded ? "По загрузке" : "По обновлению").tag(0)
                    Text("Недавно открытые").tag(1)
                    Text("По названию").tag(2)
                    Text("По числу новых глав").tag(3)
                }.pickerStyle(.inline)
            } label: { Label("Сортировка",systemImage:"arrow.up.arrow.down") }
            Menu {
                Picker("Фильтр",selection:$filter) {
                    Text("Все").tag(0)
                    Text("Отслеживаемые").tag(1)
                    Text("С новыми главами").tag(2)
                    Text("Закреплённые").tag(3)
                    Text("Начатые").tag(4)
                }.pickerStyle(.inline)
            } label: { Label("Фильтр",systemImage:"line.3.horizontal.decrease") }
            Button("Обновить",systemImage:"arrow.clockwise") { Task { await refresh() } }.disabled(api.busy)
        } label: { Image(systemName:"ellipsis") }.accessibilityLabel("Вид и сортировка")
    }
    private func actions(_ books:[Book]) -> some View {
        let all = Set(books.map(\.id))
        let unpin = selection.isSubset(of:pins)
        return HStack {
            Button(selection == all ? "Снять выбор" : "Выбрать все") { selection = selection == all ? [] : all }
            Spacer()
            Text("\(selection.count)").monospacedDigit()
            Spacer()
            Menu {
                Button(unpin ? "Открепить" : "Закрепить",systemImage:unpin ? "pin.slash" : "pin") {
                    if unpin { pins.subtract(selection) } else { pins.formUnion(selection) }
                    UserDefaults.standard.set(Array(pins),forKey:pinKey)
                    finish()
                }
                Button("Обновления просмотрены",systemImage:"checkmark") {
                    following.acknowledge(api.owner,selection); finish()
                }.disabled(privacy)
            } label: { Label("Действия",systemImage:"ellipsis.circle") }.disabled(selection.isEmpty)
        }.font(.subheadline.bold()).padding().background(.bar)
    }
    @ViewBuilder private func controls(_ total:Int) -> some View {
        Picker("Раздел",selection:$downloaded) {
            Text("Все").tag(false)
            Text("Скачанные").tag(true)
        }.pickerStyle(.segmented).disabled(editing)
        HStack {
            if !downloaded && api.user != nil {
                Menu {
                    ForEach(api.folders.keys.sorted(),id:\.self) { key in
                        Button(api.folders[key] ?? "") { api.perform { try await api.load(key) } }
                    }
                } label: { Label(api.folders[api.folder] ?? "Все папки",systemImage:"folder") }
                    .disabled(api.busy || editing).lineLimit(1)
            }
            Spacer()
            NavigationLink { OfflineView() } label: {
                Label("Загрузки · \(total)",systemImage:"arrow.down.circle.fill")
            }
        }.font(.subheadline.weight(.semibold)).frame(minHeight:38)
        if filter != 0 {
            Button { filter = 0; finish() } label: {
                Label(["Все","Отслеживаемые","С новыми главами","Закреплённые","Начатые"][filter],systemImage:"xmark.circle.fill")
            }.font(.caption.bold()).buttonStyle(.bordered)
        }
        if !downloaded {
            if api.user == nil && !api.busy { SignIn().buttonStyle(.bordered) }
            if pending.entries.contains(where:{$0.owner == api.owner}), !privacy, api.user != nil {
                Button("Синхронизировать офлайн-прогресс") { Task { await pending.drain(api) } }
            }
            if let message = api.warning { Text(message).foregroundStyle(.orange).font(.footnote) }
        }
    }
    var body:some View {
        let useRows = rows || typeSize.isAccessibilitySize
        let files = available
        let counts = news
        let books = visible(files,counts)
        let sizes = Dictionary(grouping:files,by:{$0.book.id}).mapValues{$0.count}
        let unread = counts.values.reduce(0,+)
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                controls(files.count)
                if books.isEmpty && (!api.busy || downloaded) {
                    ContentUnavailableView(downloaded ? "Нет скачанных тайтлов" : "Тайтлов пока нет",systemImage:downloaded ? "arrow.down.circle" : "books.vertical",description:Text(filter != 0 ? "Сбросьте фильтр, чтобы увидеть все тайтлы." : downloaded ? "Скачайте главы в карточке тайтла." : "Добавьте закладку или включите отслеживание в карточке тайтла."))
                }
                LazyVGrid(columns:useRows ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum:102,maximum:174),spacing:12,alignment:.top)],alignment:.leading,spacing:16) {
                    ForEach(books) { book in
                        Button { select(book) } label: {
                            ShelfTile(book:book,row:useRows,pinned:pins.contains(book.id),count:counts[book.id] ?? 0,offline:sizes[book.id] ?? 0,editing:editing,checked:selection.contains(book.id))
                        }.buttonStyle(.plain)
                    }
                }
                if !downloaded && api.busy { ProgressView().frame(maxWidth:.infinity) }
                else if !downloaded && api.more {
                    Button("Загрузить ещё") { api.perform { try await api.load(api.folder,append:true) } }.frame(maxWidth:.infinity)
                }
            }.padding(.horizontal,16).padding(.vertical,10)
        }.background(Color(uiColor:.systemBackground)).navigationTitle("Библиотека")
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                if editing { Button("Готово") { finish() } }
                else {
                    Button { updates = true } label: {
                        Image(systemName:unread > 0 ? "bell.fill" : "bell")
                            .overlay(alignment:.topTrailing) { ChapterBadge(count:unread).fixedSize().offset(x:9,y:-6) }
                    }.accessibilityLabel("Обновления, новых глав \(unread)")
                    options
                }
            }
        }
        .safeAreaInset(edge:.bottom) { if editing { actions(books) } }
        .onReceive(NotificationCenter.default.publisher(for:.cloudApplied)) { _ in localState() }
        .refreshable { await refresh() }.onAppear { localState() }
        .onChange(of:api.owner) { _,_ in finish(); filter = 0; selected = nil; openLocal = nil; localState() }
        .onChange(of:privacy) { _,_ in localState() }
        .onChange(of:downloaded) { _,_ in filter = 0; finish() }
        .navigationDestination(item:$openLocal) { id in OfflineView(slug:id) }
        .sheet(item:$selected,onDismiss:localState) { Contents(book:$0) }
        .sheet(isPresented:$updates,onDismiss:localState) { UpdatesView() }
    }
}

private struct UpdatesView:View {
    @EnvironmentObject private var api:Service
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var following = Following.shared
    @AppStorage("privateReading") private var privacy = false
    @State private var selected:Book?
    var body:some View {
        let list = following.entries.filter{$0.owner == api.owner && $0.count > 0}
            .sorted{($0.checkedAt ?? .distantPast) > ($1.checkedAt ?? .distantPast)}
        NavigationStack {
            List {
                NavigationLink { Watchlist() } label: { Label("Отслеживаемые",systemImage:"bell") }
                if privacy { Text("Проверка обновлений приостановлена в приватном режиме.").foregroundStyle(.secondary) }
                else if following.checking { ProgressView("Проверяем главы…") }
                else if following.incomplete { Text("Часть тайтлов не удалось проверить. Потяните вниз, чтобы повторить.").foregroundStyle(.orange) }
                if !list.isEmpty {
                    Button("Отметить все просмотренными") { following.acknowledge(api.owner,Set(list.map(\.id))) }.disabled(privacy)
                } else if !following.checking {
                    ContentUnavailableView("Новых глав пока нет",systemImage:"bell",description:Text("Нажмите колокольчик в карточке тайтла, чтобы следить за выходом глав."))
                }
                ForEach(list) { entry in
                    Button { selected = entry.book } label: {
                        BookLine(book:entry.book,detail:"Новых глав · \(entry.count)   Последняя · \(entry.latestNumber ?? "—")")
                    }.swipeActions {
                        Button("Просмотрено",systemImage:"checkmark") { following.acknowledge(api.owner,[entry.id]) }.tint(.green).disabled(privacy)
                    }
                }
            }.navigationTitle("Обновления").toolbar { Button("Готово") { dismiss() } }
            .task { await following.check(manual:true) }
            .refreshable { await following.check(manual:true) }
            .sheet(item:$selected) { Contents(book:$0) }
        }
    }
}
