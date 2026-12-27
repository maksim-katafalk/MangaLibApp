import SwiftUI

struct LibraryView:View {
    @EnvironmentObject var api:Service
    @ObservedObject var pending = OfflineSync.shared
    @State private var selected:Book?
    @ObservedObject var shelf = Shelf.shared
    var body:some View {
        List {
            Section {
                NavigationLink { OfflineView() } label: {
                    Label("Загрузки",systemImage:"arrow.down.circle.fill").foregroundStyle(.tint)
                    Spacer()
                    Text("\(shelf.items.filter{$0.owner == api.owner && $0.complete}.count)").foregroundStyle(.secondary)
                }
                NavigationLink { Watchlist() } label: { Label("Отслеживаемые",systemImage:"bell").foregroundStyle(.tint) }
            }
            if api.user == nil {
                Section("Закладки на сайте") {
                    if api.busy { ProgressView() } else { SignIn() }
                    Text(api.warning ?? "Для доступа к папкам MangaLib нужен аккаунт. Поиск и открытые главы доступны гостям.").font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                Section {
                    if pending.entries.contains(where:{$0.owner == api.owner}), !Privacy.isOn {
                        Button("Синхронизировать офлайн-прогресс") { Task { await pending.drain(api) } }
                    }
                    if let message = api.warning { Text(message).foregroundStyle(.orange) }
                    Menu {
                        ForEach(api.folders.keys.sorted(),id:\.self) { key in
                            Button(api.folders[key] ?? "") { api.perform { try await api.load(key) } }
                        }
                    } label: { Label(api.folders[api.folder] ?? "Все папки",systemImage:"folder") }.disabled(api.busy)
                }
                Section("Сначала обновлённые") {
                    if api.books.isEmpty && !api.busy { Text("В папке пока нет тайтлов").foregroundStyle(.secondary) }
                    ForEach(api.books) { entry in
                        Button { selected = entry } label: {
                            BookLine(book:entry,detail:entry.page.map{"Страница \($0)"} ?? "Открыть главы")
                        }
                    }
                    if api.busy { ProgressView() }
                    else if api.more { Button("Показать ещё") { api.perform { try await api.load(api.folder,append:true) } } }
                }
            }
        }.scrollContentBackground(.hidden).background(Color.black).navigationTitle("Библиотека")
        .toolbar {
            if api.user != nil {
                Button("Обновить",systemImage:"arrow.clockwise") { api.perform { try await api.reload() } }.disabled(api.busy)
            }
        }
        .sheet(item:$selected) { Contents(book:$0) }
    }
}

struct HistoryView:View {
    @EnvironmentObject var api:Service
    @AppStorage("privateReading") var incognito = false
    @State private var items:[Visit] = []
    @State private var selected:Book?
    @State private var clear = false
    func refresh() { items = incognito ? [] : Visit.list(api.owner) }
    var body:some View {
        List(items) { item in
            Button { selected = item.book } label: {
                VStack(alignment:.leading,spacing:9) {
                    BookLine(book:item.book,detail:"Глава \(item.edition.num) · стр. \(item.page)")
                    Text(item.date.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(.secondary)
                }
            }.swipeActions {
                Button("Удалить",role:.destructive) { OfflineSync.shared.forget(api.owner,item.id); Visit.erase(api.owner,book:item.id); refresh() }
            }
        }.scrollContentBackground(.hidden).background(Color.black)
        .overlay {
            if items.isEmpty {
                ContentUnavailableView(incognito ? "Приватный режим" : "Здесь появятся прочитанные тайтлы",systemImage:incognito ? "eye.slash" : "clock",description:Text(incognito ? "История скрыта, прогресс не сохраняется." : "История хранится только на устройстве."))
            }
        }
        .navigationTitle("История")
        .toolbar { if !items.isEmpty { Button("Очистить") { clear = true } } }
        .confirmationDialog("Удалить историю и локальные позиции чтения? Закладки на сайте останутся.",isPresented:$clear,titleVisibility:.visible) {
            Button("Удалить",role:.destructive) { OfflineSync.shared.forget(api.owner); Visit.erase(api.owner); refresh() }
        }
        .onAppear { refresh() }.onChange(of:api.user) { _,_ in refresh() }.onChange(of:incognito) { _,_ in refresh() }
        .sheet(item:$selected,onDismiss:refresh) { Contents(book:$0) }
    }
}

struct OfflineView:View {
    @EnvironmentObject var api:Service
    @ObservedObject var shelf = Shelf.shared
    @AppStorage("privateReading") var incognito = false
    @ObservedObject var batches = DownloadQueue.shared
    @State private var selected:SavedChapter?
    var chapters:[SavedChapter] { shelf.items.filter{$0.owner == api.owner} }
    var body:some View {
        List(chapters) { chapter in
            VStack(alignment:.leading,spacing:8) {
                Button { selected = chapter } label: {
                    VStack(alignment:.leading,spacing:5) {
                        Text(chapter.book.title).font(.headline).foregroundStyle(.white)
                        Text("\(chapter.edition.title) · \(chapter.edition.team)").font(.subheadline).foregroundStyle(.secondary)
                        if chapter.complete { Label("Читать офлайн",systemImage:"checkmark.circle.fill").font(.caption) }
                    }
                }.buttonStyle(.borderless).disabled(!chapter.complete)
                if !chapter.complete {
                    ProgressView(value:Double(chapter.done.count),total:Double(chapter.leaves.count))
                    Text("Загружено \(chapter.done.count) из \(chapter.leaves.count)").font(.caption)
                    if !chapter.failures.isEmpty { Button("Повторить ошибки (\(chapter.failures.count))") { shelf.retry(chapter) }.buttonStyle(.borderless).disabled(incognito) }
                }
            }.swipeActions { Button("Удалить",role:.destructive) { shelf.remove(chapter) } }
        }.overlay {
            if chapters.isEmpty && !batches.batches.contains(where:{$0.owner == api.owner}) { ContentUnavailableView("Загрузок пока нет",systemImage:"arrow.down.circle",description:Text("Нажмите на стрелку рядом с главой в карточке тайтла.")) }
        }.safeAreaInset(edge:.top) { QueueStatus() }.navigationTitle("Загрузки").onAppear { batches.wake(api) }
        .fullScreenCover(item:$selected) { chapter in
            let key = "place.\(chapter.owner).\(chapter.book.id)"
            let editions = chapters.filter{$0.book.id == chapter.book.id && $0.complete}.map(\.edition).sorted{$0.order < $1.order}
            let saved = incognito ? nil : Spot.read(key+".\(chapter.edition.id)")
            Reader(book:chapter.book,list:editions,key:key,mark:.constant(nil),start:ReadingStart(edition:chapter.edition,spot:saved ?? Spot(chapter.edition.id,1)),offline:true)
        }
    }
}

struct Watchlist:View {
    @EnvironmentObject var api:Service
    @ObservedObject var following = Following.shared
    @State var selected:Book?
    var items:[Followed] { following.entries.filter{$0.owner == api.owner} }
    var body:some View {
        List(items) { entry in
            Button { selected = entry.book } label: { BookLine(book:entry.book) }
                .swipeActions {
                    Button("Не следить",role:.destructive) { following.entries.removeAll{$0.id == entry.id && $0.owner == api.owner} }
                }
        }.navigationTitle("Отслеживаемые")
        .overlay { if items.isEmpty { ContentUnavailableView("Нет подписок",systemImage:"bell",description:Text("Нажмите на колокольчик в карточке тайтла.")) } }
        .refreshable { await following.check() }
        .sheet(item:$selected) { Contents(book:$0) }
    }
}

struct SettingsView:View {
    @EnvironmentObject var api:Service
    @AppStorage("privateReading") var incognito = false
    @AppStorage("accent") var accent = 0
    @AppStorage("searchList") var rows = false
    @AppStorage("searchColumns") var columns = 3
    @AppStorage("chapterStyle") var chapterStyle = 0
    var chosen:Color { Accent.color(accent) }
    @AppStorage("manualOnly") var manualOnly = false
    @AppStorage("reader.mode") var mode = 0
    @AppStorage("noAdvance") var noAdvance = false
    @AppStorage("hideCredits") var hideCredits = false
    @AppStorage("offlineAlerts") var files = false
    @AppStorage("chapterAlerts") var chapters = false
    @State private var denied = false
    @State private var cache = 0
    @State private var confirmLogout = false
    @ObservedObject private var shelf = Shelf.shared
    var account:some View {
        Section("Аккаунт") {
            if let uid = api.user {
                HStack(spacing:12) {
                    if let avatar = api.avatar { BookCover(url:avatar).frame(width:52,height:52).clipShape(Circle()) }
                    else { Image(systemName:"person.crop.circle.fill").font(.largeTitle) }
                    VStack(alignment:.leading) {
                        Text(api.name).bold()
                        Text("ID \(String(uid))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Link("Изменить аватар на MangaLib",destination:URL(string:"https://mangalib.org/ru/user/\(uid)/settings/info/avatar")!)
                Link("Редактировать профиль",destination:URL(string:"https://mangalib.org/ru/user/\(uid)/settings/info")!)

                Button("Обновить профиль") { api.perform { try await api.restore() } }.disabled(api.busy)
            } else { SignIn() }
            NavigationLink { InsightsView() } label: { Label("Статистика чтения",systemImage:"chart.bar.fill").foregroundStyle(chosen) }
            if let warning = api.warning { Text(warning).font(.footnote).foregroundStyle(.orange) }
            if api.hasLogin { Button("Выйти",role:.destructive) { confirmLogout = true }.disabled(api.busy) }
        }
    }
    var interface:some View {
        Section("Интерфейс") {
            VStack(alignment:.leading,spacing:10) {
                Text("Акцентный цвет")
                LazyVGrid(columns:[GridItem(.adaptive(minimum:34))],spacing:10) {
                    ForEach(Accent.colors.indices,id:\.self) { i in
                        Button { accent = i } label: {
                            Circle().fill(Accent.colors[i]).frame(width:32,height:32)
                                .overlay { if i == accent { Image(systemName:"checkmark").bold().foregroundStyle(.black) } }
                        }.buttonStyle(.plain).accessibilityLabel(Accent.names[i]).accessibilityAddTraits(i == accent ? .isSelected : [])
                    }
                }
            }
            NavigationLink { LayoutOptions() } label: {
                LabeledContent("Отображение поиска") {
                    Text(rows ? "Список" : "\(columns) столбца").foregroundStyle(chosen)
                }.foregroundStyle(chosen)
            }
            NavigationLink { LayoutOptions(chapters:true) } label: {
                LabeledContent("Список глав") {
                    Text(ChapterPreview.names[min(max(0,chapterStyle),2)]).foregroundStyle(chosen)
                }.foregroundStyle(chosen)
            }
        }
    }
    @ViewBuilder var reading:some View {
        Section {
            Toggle("Приватный режим",isOn:$incognito)
        } header: { Text("Читалка") } footer: {
            Text("Скрывает историю, приостанавливает статистику и сохранение прогресса. Новые загрузки, уведомления и дисковый кеш страниц отключены.")
        }
        Section {
            Toggle("Автосинхронизация",isOn:Binding(get:{!incognito && !manualOnly},set:{ manualOnly = !$0 })).disabled(incognito)
        } footer: {
            Text("Отправляет позицию на MangaLib после паузы в чтении. Для новой закладки один раз выберите папку в читалке.")
        }
        Section {
            Menu {
                Picker("Чтение",selection:$mode) {
                    Text("Лента").tag(0)
                    Text("Слева направо").tag(1)
                    Text("Справа налево").tag(2)
                }
            } label: {
                HStack { Text("Чтение").foregroundStyle(Color.primary); Spacer()
                    Text(mode == 0 ? "Лента" : mode == 1 ? "Слева направо" : "Справа налево")
                    Image(systemName:"chevron.up.chevron.down").font(.caption)
                }.foregroundStyle(chosen)
            }
            Toggle("Продолжать следующую главу",isOn:Binding(get:{!noAdvance},set:{noAdvance = !$0}))
        }
        Section {
            Toggle("Скрывать рекламу · бета",isOn:$hideCredits)
        } footer: {
            Text("На устройстве проверяются первые и последние три страницы. Фильтр ищет рекламу, набор в команду и титры. Ошибочно скрытые страницы можно вернуть через меню читалки.")
        }
    }
    func permission(_ value:Binding<Bool>) -> Binding<Bool> {
        Binding(get:{value.wrappedValue},set:{on in
            if !on { value.wrappedValue = false; LifeCycle.plan(); return }
            Task {
                let allowed = await Notices.enable()
                value.wrappedValue = allowed
                denied = !allowed
                LifeCycle.plan()
            }
        })
    }
    var body:some View {
        Form {
            account
            interface
            reading
            Section {
                Toggle("Новые главы",isOn:permission($chapters)).disabled(incognito)
                Toggle("Загрузка завершена",isOn:permission($files)).disabled(incognito)
                NavigationLink { Watchlist() } label: { Text("Отслеживаемые").foregroundStyle(chosen) }
            } header: { Text("Уведомления") } footer: {
                Text("Колокольчик в карточке включает отслеживание на этом устройстве. Обновления проверяются при открытии и когда iOS разрешает фоновую работу.")
            }
            Section("На устройстве") {
                if !incognito { LabeledContent("Тайтлов в истории",value:String(Visit.list(api.owner).count)) }
                NavigationLink { OfflineView() } label: { Text("Загрузки").foregroundStyle(chosen) }
                Button("Очистить кеш · \(ByteCountFormatter.string(fromByteCount:Int64(cache),countStyle:.file))") {
                    Task { await PageBytes.shared.clear(); cache = await PageBytes.shared.size() }
                }
                Text("Скачанные главы останутся на устройстве.").font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Text("MangaLib · 0.4.0 · сборка \(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "—")").font(.footnote).foregroundStyle(.secondary)
            }
        }.toggleStyle(ContrastToggle(color:chosen,white:accent == 0))
        .navigationTitle("Настройки").task { cache = await PageBytes.shared.size() }
        .onChange(of:manualOnly) { _,manual in if manual { OfflineSync.shared.forget(api.owner) } }
        .confirmationDialog("Выйти из аккаунта? Загрузки профиля будут скрыты до следующего входа.",isPresented:$confirmLogout,titleVisibility:.visible) {
            Button("Выйти",role:.destructive) { api.logout() }
        }
        .alert("Разрешите уведомления в настройках iOS",isPresented:$denied) {
            Button("Настройки") { UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!) }
            Button("Закрыть",role:.cancel) {}
        }
    }
}
