import SwiftUI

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
                Button("Удалить",role:.destructive) { OfflineSync.shared.forget(api.owner,item.id); Visit.erase(api.owner,book:item.id); refresh() }.tint(.red)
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
    var slug:String? = nil
    @State private var editing = false
    @State private var marked = Set<UUID>()
    @State private var confirm = false
    @State private var clearAll = false
    @State private var pending = Set<UUID>()
    private func reset() { marked.removeAll(); pending.removeAll(); editing = false; confirm = false }
    private func ask(_ ids:Set<UUID>,all:Bool = false) { clearAll = all; pending = ids; confirm = true }
    @EnvironmentObject var api:Service
    @ObservedObject var shelf = Shelf.shared
    @AppStorage("privateReading") var incognito = false
    @ObservedObject var batches = DownloadQueue.shared
    @State private var selected:SavedChapter?
    var chapters:[SavedChapter] {
        let current = shelf.items.filter{$0.owner == api.owner && (slug == nil || ($0.book.id == slug && $0.complete))}
        return slug == nil ? current : current.sorted{$0.edition.order < $1.edition.order}
    }
    private var hasQueue:Bool { slug == nil && batches.batches.contains{$0.owner == api.owner} }
    private func chapterRow(_ chapter:SavedChapter) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Button {
                if editing {
                    if !marked.insert(chapter.id).inserted { marked.remove(chapter.id) }
                } else { selected = chapter }
            } label: {
                HStack(spacing:12) {
                    if editing {
                        Image(systemName:marked.contains(chapter.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(.tint)
                    }
                    VStack(alignment:.leading,spacing:6) {
                        if slug == nil { Text(chapter.book.title).font(.headline).lineLimit(2) }
                        Text(chapter.edition.lineTitle).font(slug == nil ? .subheadline : .headline)
                        Text(chapter.edition.team).font(.caption).foregroundStyle(.secondary)
                        if chapter.complete && slug == nil {
                            Label("Читать офлайн",systemImage:"checkmark.circle.fill").foregroundStyle(.tint).font(.caption)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).multilineTextAlignment(.leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!editing && !chapter.complete)
            if !chapter.complete {
                ProgressView(value:Double(chapter.done.count),total:Double(max(1,chapter.leaves.count)))
                Text("Загружено \(chapter.done.count) из \(chapter.leaves.count)").font(.caption)
                if !chapter.failures.isEmpty && !editing {
                    Button("Повторить ошибки (\(chapter.failures.count))") { shelf.retry(chapter) }.buttonStyle(.borderless).disabled(incognito)
                }
            }
        }.padding(.vertical,4).swipeActions(edge:.trailing,allowsFullSwipe:false) {
            if !editing {
                Button(role:.destructive) { shelf.remove([chapter.id],owner:api.owner) } label: {
                    Label("Удалить",systemImage:"trash.fill").foregroundStyle(.white)
                }.tint(.red)
            }
        }
    }
    var body:some View {
        let list = chapters
        let ids = Set(list.map(\.id))
        List(list) { chapter in chapterRow(chapter) }
        .overlay {
            if list.isEmpty && !hasQueue {
                ContentUnavailableView("Загрузок пока нет",systemImage:"arrow.down.circle",description:Text("Выберите «Скачать главы» в карточке тайтла."))
            }
        }
        .safeAreaInset(edge:.top) { if slug == nil && !editing { QueueStatus() } }
        .safeAreaInset(edge:.bottom) {
            if editing {
                HStack {
                    Button(marked == ids ? "Снять выбор" : "Выбрать все") { marked = marked == ids ? [] : ids }
                    Spacer()
                    Button(role:.destructive) { ask(marked) } label: {
                        Label("Удалить · \(marked.count)",systemImage:"trash.fill")
                    }.tint(.red).disabled(marked.isEmpty)
                }.font(.subheadline.bold()).padding().background(.bar)
            }
        }
        .navigationTitle(slug == nil ? "Загрузки" : (list.first?.book.title ?? "Скачанные главы"))
        .navigationBarTitleDisplayMode(slug == nil ? .large : .inline)
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                if !list.isEmpty {
                    Button(editing ? "Готово" : "Выбрать") { if editing { reset() } else { editing = true } }
                }
                if !list.isEmpty || hasQueue {
                    Menu {
                        Button("Удалить все",systemImage:"trash.fill",role:.destructive) { ask(ids,all:true) }
                    } label: { Image(systemName:"ellipsis") }.accessibilityLabel("Управление загрузками")
                }
            }
        }
        .confirmationDialog(clearAll ? (slug == nil ? "Удалить все загрузки этого профиля и остановить очередь?" : "Удалить все скачанные главы этого тайтла?") : "Удалить выбранные главы (\(pending.count))?",isPresented:$confirm,titleVisibility:.visible) {
            Button(clearAll ? "Удалить все" : "Удалить",role:.destructive) {
                shelf.remove(pending,owner:api.owner,all:clearAll && slug == nil)
                reset()
            }
            Button("Отмена",role:.cancel) {}
        } message: { Text("Закладки на MangaLib и история чтения сохранятся.") }
        .onAppear { batches.wake(api) }
        .onChange(of:api.owner) { _,_ in reset(); selected = nil }
        .onChange(of:ids) { _,now in marked.formIntersection(now); if now.isEmpty { reset() } }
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
                    Button("Не следить",role:.destructive) { following.entries.removeAll{$0.id == entry.id && $0.owner == api.owner} }.tint(.red)
                }
        }.navigationTitle("Отслеживаемые")
        .overlay { if items.isEmpty { ContentUnavailableView("Нет подписок",systemImage:"bell",description:Text("Нажмите на колокольчик в карточке тайтла.")) } }
        .refreshable { await following.check(manual:true) }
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
    @AppStorage("hideIsland") var hideIsland = false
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
            NavigationLink { IconPicker() } label: { Label("Иконка приложения",systemImage:"app.dashed").foregroundStyle(chosen) }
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
                Toggle("Завершение всей загрузки",isOn:permission($files)).disabled(incognito)
                Toggle("Загрузки в Dynamic Island",isOn:Binding(get:{!hideIsland},set:{ hideIsland = !$0; DownloadQueue.shared.refreshProgress() })).disabled(incognito)
                NavigationLink { Watchlist() } label: { Text("Отслеживаемые").foregroundStyle(chosen) }
            } header: { Text("Уведомления") } footer: {
                Text("Уведомление приходит после загрузки всей группы. На экране блокировки может быть видно название тайтла. Колокольчик в карточке включает отслеживание новых глав на этом устройстве.")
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
                Text("MangaLib · 0.5.0 · сборка \(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "—")").font(.footnote).foregroundStyle(.secondary)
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
