import SwiftUI

struct HistoryView:View {
    @AppStorage("accent") private var accent = Accent.standard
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
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView(incognito ? "Приватный режим" : "Здесь появятся прочитанные тайтлы",systemImage:incognito ? "eye.slash" : "clock",description:Text(incognito ? "История скрыта, прогресс не сохраняется." : "Откройте главу, чтобы продолжить чтение позже."))
            }
        }
        .oledSurface().navigationTitle("История")
        .toolbar { if !items.isEmpty { Button { clear = true } label: { Text("Очистить").foregroundStyle(Accent.color(accent)) } } }
        .alert("Очистить историю и локальные позиции чтения?",isPresented:$clear) {
            Button("Отмена",role:.cancel) {}
            Button("Удалить",role:.destructive) { OfflineSync.shared.forget(api.owner); Visit.erase(api.owner); refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for:.cloudApplied)) { _ in refresh() }
        .onAppear { refresh() }.onChange(of:api.owner) { _,_ in selected = nil; clear = false; refresh() }.onChange(of:incognito) { _,_ in refresh() }
        .sheet(item:$selected,onDismiss:refresh) { Contents(book:$0) }
    }
}

struct OfflineView:View {
    @AppStorage("accent") private var accent = Accent.standard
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
    @AppStorage("downloads.order") private var order = 0
    @AppStorage("downloads.bookOrder") private var bookOrder = 3
    private var sorting:Binding<Int> { slug == nil ? $order : $bookOrder }
    private var sortMenu:some View {
        Menu {
            Picker("Порядок глав",selection:sorting) {
                Text("Сначала новые загрузки").tag(0)
                Text("Сначала старые загрузки").tag(1)
                if slug == nil { Text("По названию").tag(2) }
                Text("По возрастанию глав").tag(3)
                Text("По убыванию глав").tag(4)
                if slug == nil { Text("Сначала незавершённые").tag(5) }
            }.pickerStyle(.inline)
        } label: { Label("Сортировка",systemImage:"arrow.up.arrow.down") }
    }
    var chapters:[SavedChapter] {
        let current = shelf.items.filter{$0.owner == api.owner && (slug == nil || ($0.book.id == slug && $0.complete))}
        let mode = sorting.wrappedValue
        switch mode {
        case 1:return Array(current.reversed())
        case 2,3,4:
            return current.sorted { a,b in
                if mode == 2 && a.book.title != b.book.title { return a.book.title.localizedStandardCompare(b.book.title) == .orderedAscending }
                if a.edition.order == b.edition.order { return a.book.title.localizedStandardCompare(b.book.title) == .orderedAscending }
                return mode == 4 ? a.edition.order > b.edition.order : a.edition.order < b.edition.order
            }
        case 5:return current.sorted { !$0.complete && $1.complete }
        default:return current
        }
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
                            .font(.title2).foregroundStyle(Accent.color(accent))
                    }
                    if slug == nil {
                        BookCover(url:chapter.book.cover).frame(width:48,height:68).clipShape(RoundedRectangle(cornerRadius:8))
                    }
                    VStack(alignment:.leading,spacing:6) {
                        if slug == nil { Text(chapter.book.title).font(.headline).lineLimit(2) }
                        Text(chapter.edition.lineTitle).font(slug == nil ? .subheadline : .headline)
                        Text(chapter.edition.team).font(.caption).foregroundStyle(.secondary)
                        if chapter.complete && slug == nil {
                            Label("Читать офлайн",systemImage:"checkmark.circle.fill").foregroundStyle(Accent.color(accent)).font(.caption)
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
        .oledSurface().navigationTitle(slug == nil ? "Загрузки" : (list.first?.book.title ?? "Скачанные главы"))
        .navigationBarTitleDisplayMode(slug == nil ? .large : .inline)
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                if !list.isEmpty {
                    Button { if editing { reset() } else { editing = true } } label: { Text(editing ? "Готово" : "Выбрать").foregroundStyle(Accent.color(accent)) }
                }
                if !list.isEmpty || hasQueue {
                    Menu {
                        if list.count > 1 { sortMenu; Divider() }
                        Button("Удалить все",systemImage:"trash.fill",role:.destructive) { ask(ids,all:true) }
                    } label: { Image(systemName:"ellipsis").foregroundStyle(Accent.color(accent)) }.accessibilityLabel("Управление загрузками")
                }
            }
        }
        .alert(clearAll ? "Удалить все загрузки?" : "Удалить выбранные главы (\(pending.count))?",isPresented:$confirm) {
            Button(clearAll ? "Удалить все" : "Удалить",role:.destructive) {
                shelf.remove(pending,owner:api.owner,all:clearAll && slug == nil)
                reset()
            }
            Button("Отмена",role:.cancel) {}
        } message: {
            Text(clearAll && slug == nil
                 ? "Все главы этого профиля будут удалены с устройства, а очередь остановлена. История и закладки сохранятся."
                 : "Главы будут удалены с устройства. История и закладки сохранятся.")
        }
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
        }.oledSurface().navigationTitle("Отслеживаемые")
        .overlay { if items.isEmpty { ContentUnavailableView("Нет подписок",systemImage:"bell",description:Text("Нажмите на колокольчик в карточке тайтла.")) } }
        .refreshable { await following.check(manual:true) }
        .sheet(item:$selected) { Contents(book:$0) }
    }
}

private struct SettingsGlyph:View {
    let symbol:String
    let color:Color
    @ScaledMetric(relativeTo:.body) private var size:CGFloat = 29
    var body:some View {
        let side = min(38,max(27,size))
        let shape = RoundedRectangle(cornerRadius:side*0.235,style:.continuous)
        Image(systemName:symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size:side*0.56,weight:.medium))
            .foregroundStyle(.white)
            .frame(width:side,height:side)
            .background {
                shape.fill(color)
                    .overlay(shape.fill(LinearGradient(colors:[.white.opacity(0.17),.clear,.black.opacity(0.08)],
                                                       startPoint:.top,endPoint:.bottom)))
                    .overlay(shape.strokeBorder(.white.opacity(0.13),lineWidth:0.5))
            }
            .accessibilityHidden(true)
    }
}

struct SettingsView:View {
    @EnvironmentObject var api:Service
    @AppStorage("privateReading") var incognito = false
    @AppStorage("accent") var accent = Accent.standard
    @AppStorage("searchList") var rows = false
    @AppStorage("searchColumns") var columns = 3
    @AppStorage("chapterStyle") var chapterStyle = 0
    var chosen:Color { Accent.color(accent) }
    @AppStorage("reader.mode") var mode = 0
    @AppStorage("theme") var theme = 2
    @AppStorage("hideCredits") var hideCredits = false
    @AppStorage("hideIsland") var hideIsland = false
    @AppStorage("offlineAlerts") var files = false
    @AppStorage("chapterAlerts") var chapters = false
    @State private var denied = false
    @State private var cache = 0
    @AppStorage("reader.chapterArrows") private var arrows = false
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
                NavigationLink { EditAccount(uid:uid,photoOnly:true) } label: {
                    category("Изменить аватар","camera.fill",.gray)
                }.disabled(incognito)
                NavigationLink { EditAccount(uid:uid,photoOnly:false) } label: {
                    category("Редактировать профиль","person.fill",.blue)
                }.disabled(incognito)
                Button { api.retryConnection() } label: {
                    category(api.restoring ? "Обновляем профиль…" : "Обновить профиль","arrow.clockwise",.teal)
                }.disabled(api.busy || api.restoring)
            } else { SignIn() }
            NavigationLink { InsightsView() } label: { category("Статистика чтения","chart.bar.fill",.indigo) }
            if api.hasLogin, let warning = api.online == false ? ConnectionNotice.offline : api.connectionError {
                Label(warning,systemImage:api.online == false ? "wifi.slash" : "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
            }
            if let warning = api.warning { Text(warning).font(.footnote).foregroundStyle(.secondary) }
            if api.hasLogin {
                Button(role:.destructive) { confirmLogout = true } label: {
                    Label { Text("Выйти").foregroundStyle(.red) } icon: {
                        SettingsGlyph(symbol:"rectangle.portrait.and.arrow.right",color:.red)
                    }
                }.disabled(api.busy)
            }
        }
    }
    var interface:some View {
        Section("Интерфейс") {
            VStack(alignment:.leading,spacing:10) {
                category("Тема","circle.lefthalf.filled",.indigo)
                Picker("Тема",selection:$theme) {
                    Text("Авто").tag(0)
                    Text("Светлая").tag(1)
                    Text("Тёмная").tag(2)
                }.pickerStyle(.segmented)
            }.padding(.vertical,6)
            VStack(alignment:.leading,spacing:10) {
                category("Акцентный цвет","paintpalette.fill",.pink)
                LazyVGrid(columns:[GridItem(.adaptive(minimum:34))],spacing:10) {
                    ForEach(Accent.colors.indices,id:\.self) { i in
                        Button { accent = i } label: {
                            Circle().fill(Accent.colors[i]).frame(width:31,height:31)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.17),lineWidth:1))
                                .overlay { if i == accent { Image(systemName:"checkmark").bold().foregroundStyle(.black) } }
                        }.buttonStyle(.plain).frame(minHeight:40).accessibilityLabel(Accent.names[i]).accessibilityAddTraits(i == accent ? .isSelected : [])
                    }
                }
            }
            Toggle("Стрелки смены глав в читалке",isOn:$arrows)
            NavigationLink { IconPicker() } label: { category("Иконка приложения","square.grid.2x2.fill",.indigo) }
            NavigationLink { LayoutOptions() } label: {
                HStack {
                    category("Отображение поиска","magnifyingglass",.blue)
                    Spacer(minLength:6)
                    Text(rows ? "Список" : "\(columns) столбца").foregroundStyle(chosen)
                }.foregroundStyle(chosen)
            }
            NavigationLink { LayoutOptions(chapters:true) } label: {
                HStack {
                    category("Список глав","list.bullet",.orange)
                    Spacer(minLength:6)
                    Text(ChapterPreview.names[min(max(0,chapterStyle),2)]).foregroundStyle(chosen)
                }.foregroundStyle(chosen)
            }
        }
    }
    @ViewBuilder var reading:some View {
        Section {
            NavigationLink { ReadingLayoutOptions() } label: {
                HStack {
                    category("Режим чтения","book.fill",.green)
                    Spacer(minLength:8)
                    Text(ReadingLayoutOptions.name(mode)).foregroundStyle(chosen)
                }
            }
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
    private func category(_ name:String,_ symbol:String,_ color:Color) -> some View {
        Label {
            Text(name).foregroundStyle(.primary)
        } icon: {
            SettingsGlyph(symbol:symbol,color:color)
        }
    }
    private var alerts:some View {
        Form {
            Section {
                Toggle("Новые главы",isOn:permission($chapters)).disabled(incognito)
                Toggle("Завершение всей загрузки",isOn:permission($files)).disabled(incognito)
                Toggle("Dynamic Island и Live Activities",isOn:Binding(get:{!hideIsland},set:{ hideIsland = !$0 })).disabled(incognito)
                NavigationLink { Watchlist() } label: { category("Отслеживаемые","bell.badge.fill",.red) }
            } header: { Text("Уведомления") } footer: {
                Text("Колокольчик в карточке тайтла включает отслеживание новых глав. О загрузках приходит одно уведомление на всю группу. Live Activities показывают название и прогресс на экране блокировки и в Dynamic Island.")
            }
        }.toggleStyle(AccentSwitchStyle()).tint(chosen).oledSurface().navigationTitle("Уведомления")
    }
    var body:some View {
        Form {
            account
            Section {
                NavigationLink { SyncPanel(owner:api.owner).id(api.owner) } label: {
                    category("Синхронизация","icloud.fill",.blue)
                }
            }
            Section {
                Toggle(isOn:$incognito) { category("Приватный режим","eye.slash.fill",.gray) }
            } footer: {
                Text("Скрывает историю, приостанавливает статистику и сохранение прогресса. Новые загрузки, уведомления и дисковый кеш страниц отключены.")
            }
            Section {
                NavigationLink {
                    Form { interface }.toggleStyle(AccentSwitchStyle()).tint(chosen).oledSurface().navigationTitle("Интерфейс")
                } label: { category("Интерфейс","textformat",.blue) }
                NavigationLink {
                    Form { reading }.toggleStyle(AccentSwitchStyle()).tint(chosen).oledSurface().navigationTitle("Читалка")
                } label: { category("Читалка","book.fill",.green) }
                NavigationLink { alerts } label: { category("Уведомления","bell.fill",.red) }
                NavigationLink { DownloadSettings() } label: { category("Настройки загрузок","slider.horizontal.3",.indigo) }
                NavigationLink { ServerPanel() } label: { category("Серверы MangaLib","globe",.green) }
            }
            Section {
                if !incognito {
                    HStack {
                        category("Тайтлов в истории","clock.fill",.orange)
                        Spacer()
                        Text(String(Visit.list(api.owner).count)).monospacedDigit().foregroundStyle(chosen)
                    }
                }
                NavigationLink { OfflineView() } label: { category("Загрузки","arrow.down.to.line",.blue) }

                Button {
                    Task { await PageBytes.shared.clear(); cache = await PageBytes.shared.size() }
                } label: {
                    HStack {
                        category("Очистить кеш страниц","trash.fill",.gray)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount:Int64(cache),countStyle:.file)).foregroundStyle(chosen)
                    }
                }
            } header: { Text("На устройстве") } footer: { Text("Обложки и скачанные главы останутся на устройстве.") }
            Section {
                NavigationLink { LogView() } label: { category("Журнал событий","doc.text.fill",.gray) }
            } footer: { VersionFooter() }
        }.toggleStyle(AccentSwitchStyle())

        .tint(chosen)
        .oledSurface().navigationTitle("Настройки").task { cache = await PageBytes.shared.size() }
        .alert("Выйти из аккаунта?",isPresented:$confirmLogout) {
            Button("Отмена",role:.cancel) {}
            Button("Выйти",role:.destructive) { api.logout() }
        } message: { Text("Загрузки профиля будут скрыты до следующего входа.") }
        .alert("Разрешите уведомления в настройках iOS",isPresented:$denied) {
            Button("Настройки") { UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!) }
            Button("Закрыть",role:.cancel) {}
        }
    }
}

private struct DownloadSettings:View {
    @EnvironmentObject private var api:Service
    @ObservedObject private var shelf = Shelf.shared
    @AppStorage("downloads.wifi") private var wifi = false
    @AppStorage("downloads.foreground") private var foreground = false
    @AppStorage("downloads.serial") private var serial = false
    @AppStorage("downloads.deleteRead") private var deleteRead = false
    @AppStorage("downloads.compress") private var compress = false
    @AppStorage("accent") private var accent = Accent.standard
    @State private var bytes:Int64?
    @State private var confirm = false
    private var saved:[SavedChapter] { shelf.items.filter { $0.owner == api.owner && $0.complete } }
    private var usage:String {
        guard let bytes else { return "…" }
        return bytes == 0 ? "0 КБ" : ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
    }
    private func size(_ entries:[SavedChapter]) async {
        let files = entries.map { ($0.id,$0.leaves.count) }
        let count = await Task.detached(priority:.utility) { () -> Int64 in
            var total:Int64 = 0
            for (id,length) in files {
                for j in 0..<length {
                    let info = try? SavedChapter.file(id,j).resourceValues(forKeys:[.fileSizeKey])
                    total += Int64(info?.fileSize ?? 0)
                }
            }
            return total
        }.value
        if !Task.isCancelled { bytes = count }
    }
    var body:some View {
        let entries = saved
        Form {
            Section {
                NavigationLink { OfflineView() } label: {
                    VStack(spacing:8) {
                        HStack { Text("Скачано"); Spacer(); Text(usage).monospacedDigit() }.font(.headline)
                        HStack {
                            Text("Тайтлов · \(Set(entries.map{$0.book.id}).count)")
                            Spacer()
                            Text("Глав · \(entries.count)")
                        }.font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.vertical,6)
                }
            }
            Section {
                Toggle("Только по Wi-Fi",isOn:$wifi)
                Toggle("Удалять после прочтения",isOn:Binding(get:{deleteRead},set:{ value in
                    if value { confirm = true } else { deleteRead = false }
                }))
                Toggle("Сжимать страницы",isOn:$compress)
                Toggle("Параллельная загрузка",isOn:Binding(get:{!serial},set:{serial = !$0}))
                Toggle("Фоновая загрузка",isOn:Binding(get:{!foreground},set:{foreground = !$0}))
            } header: { Text("Параметры") } footer: {
                VStack(alignment:.leading,spacing:9) {
                    Text("Ограничение Wi-Fi действует на скачивание и предзагрузку следующей главы. Открытая глава загружается по любой сети.")
                    Text("Сжатие применяется к новым страницам и может снизить качество. Размеры изображения сохраняются.")
                    Text("В фоне страницы нескольких глав заранее передаются iOS. Без параллельной загрузки используется одно соединение с сервером. Время передачи определяет iOS.")
                }
            }
        }
        .oledSurface().navigationTitle("Настройки загрузок").navigationBarTitleDisplayMode(.inline)
        .toggleStyle(AccentSwitchStyle())
        .task(id:entries.map(\.id)) { await size(entries) }
        .onChange(of:[wifi,serial,foreground]) { _,_ in shelf.policyChanged() }
        .alert("Удалять прочитанные главы?",isPresented:$confirm) {
            Button("Отмена",role:.cancel) {}
            Button("Включить",role:.destructive) { deleteRead = true }
        } message: {
            Text("После закрытия читалки офлайн-копии дочитанных глав будут удалены. История и закладки сохранятся. В приватном режиме удаления нет.")
        }
    }
}
