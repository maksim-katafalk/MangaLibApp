import SwiftUI
import UniformTypeIdentifiers

struct SyncPanel:View {
    let owner:Int
    @EnvironmentObject private var api:Service
    @ObservedObject private var store = SyncStore.shared
    @AppStorage("privateReading") private var privacy = false
    @AppStorage("accent") private var accent = Accent.standard
    @AppStorage private var enabled:Bool
    @AppStorage private var folder:Bool
    @AppStorage private var linked:String
    @AppStorage private var label:String
    @AppStorage private var last:Double
    @State private var draft = ""
    @State private var choosing = false
    @State private var candidate:String?
    @State private var notice:String?
    private var bundle:String { Bundle.main.bundleIdentifier ?? "" }
    private var connected:Bool { folder ? !label.isEmpty : !linked.isEmpty }
    init(owner:Int) {
        self.owner = owner
        let key = SyncStore.key(owner)
        _enabled = AppStorage(wrappedValue:false,key+"enabled")
        _folder = AppStorage(wrappedValue:false,key+"folder")
        _linked = AppStorage(wrappedValue:"",key+"client")
        _label = AppStorage(wrappedValue:"",key+"label")
        _last = AppStorage(wrappedValue:0.0,key+"last")
    }
    private func pick(_ url:URL) throws {
        guard api.owner == owner,!privacy,url.startAccessingSecurityScopedResource() else { throw Problem("Папка недоступна.") }
        defer { url.stopAccessingSecurityScopedResource() }
        let bookmark = try url.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
        store.resetTarget(owner)
        UserDefaults.standard.set(bookmark,forKey:SyncStore.key(owner)+"bookmark")
        label = url.lastPathComponent
        store.run(api)
    }
    @ViewBuilder private var connection:some View {
        if folder {
            Button { choosing = true } label: { Label(label.isEmpty ? "Выбрать папку" : label,systemImage:"folder") }
        } else if linked.isEmpty {
            TextField("Client ID для iOS",text:$draft,axis:.vertical)
                .textInputAutocapitalization(.never).autocorrectionDisabled().font(.callout.monospaced())
            Button("Войти через Google") {
                store.connect(api,draft.trimmingCharacters(in:.whitespacesAndNewlines))
            }.disabled(draft.isEmpty)
        } else {
            Button("Повторить вход через Google") { store.connect(api,linked) }
            Button("Отключить Google",role:.destructive) {
                do {
                    try GoogleAccess.shared.disconnect(SyncStore.account(owner,linked))
                    linked = ""
                    enabled = false
                    store.resetTarget(owner)
                } catch { notice = error.localizedDescription }
            }
        }
    }
    private func title(_ name:String) -> String {
        let value = String(name.dropFirst("MangaLib-\(owner)-".count).dropLast(5))
        if value.hasPrefix("before-"),let stamp = Double(value.dropFirst(7)) {
            return "До отката · " + Date(timeIntervalSince1970:stamp/1000).formatted(date:.abbreviated,time:.shortened)
        }
        let f = DateFormatter()
        f.calendar = Calendar(identifier:.gregorian)
        f.dateFormat = "yyyyMMdd"
        return f.date(from:value)?.formatted(date:.long,time:.omitted) ?? value
    }
    private var saved:some View {
        List {
            ForEach(store.versions,id:\.self) { name in
                Button { candidate = name } label: {
                    Label(title(name),systemImage:"clock.arrow.circlepath")
                }.disabled(store.busy || privacy)
            }
        }.navigationTitle("Сохранённые версии").navigationBarTitleDisplayMode(.inline)
        .alert("Восстановить версию?",isPresented:Binding(get:{candidate != nil},set:{if !$0 {candidate = nil}}),presenting:candidate) { name in
            Button("Отмена",role:.cancel) {}
            Button("Восстановить",role:.destructive) { store.run(api,restore:name,automatic:false) }
        } message: { name in
            Text("\(title(name))\nТекущие данные сохранятся отдельной копией. Настройки, история и статистика заменятся на подключённых устройствах. Неотправленные позиции сбросятся. Закладки на сайте сохранятся.")
        }
        .safeAreaInset(edge:.bottom) {
            if !store.status.isEmpty { Text(store.status).font(.footnote).padding().frame(maxWidth:.infinity).background(.bar) }
        }
    }
    var body:some View {
        Form {
            Section {
                Toggle("Синхронизация",isOn:$enabled)
                if enabled {
                    Picker("Где хранить",selection:$folder) {
                        Text("Google Drive").tag(false)
                        Text("Папка").tag(true)
                    }
                    connection
                }
            } footer: {
                if privacy { Text("Синхронизация приостановлена в приватном режиме.") }
                else {
                    Text("Профиль · \(owner == 0 ? "Гость" : String(owner)). На устройствах выберите один профиль и хранилище. Синхронизируются оформление, режим чтения, параметры загрузки, история, позиции, закрепления, подписки и статистика.")
                }
            }.disabled(store.busy || privacy)
            if enabled && !privacy {
                if !folder && linked.isEmpty {
                    Section {
                        LabeledContent("Bundle ID") { Text(bundle).font(.footnote).textSelection(.enabled) }
                        Button("Скопировать Bundle ID") { UIPasteboard.general.string = bundle }
                        Link("Создать клиент Personal",destination:URL(string:"https://console.cloud.google.com/auth/overview/personal")!)
                        Link("Включить Google Drive API",destination:URL(string:"https://console.cloud.google.com/apis/library/drive.googleapis.com")!)
                    } header: { Text("Подключение Google") } footer: {
                        Text("Выберите iOS и укажите Bundle ID этой установки. Включите Drive API в том же проекте и вставьте Client ID выше. Доступ ограничен скрытой папкой приложения.")
                    }
                }
                if connected || store.busy || (store.displayedOwner == owner && !store.status.isEmpty) {
                    Section {
                        if connected {
                            Button("Синхронизировать сейчас") { store.run(api,automatic:false) }.disabled(store.busy)
                            if last > 0 { LabeledContent("Последний обмен",value:Date(timeIntervalSince1970:last).formatted(date:.abbreviated,time:.shortened)) }
                        }
                        if store.displayedOwner == owner && !store.status.isEmpty {
                            HStack {
                                if store.busy { ProgressView() }
                                Text(store.status).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        if store.displayedOwner == owner && !store.versions.isEmpty {
                            NavigationLink { saved } label: { LabeledContent("Сохранённые версии",value:String(store.versions.count)) }
                        }
                    } footer: { Text("Копия создаётся при первом успешном обмене за день. Токены входа, журнал и скачанные главы остаются на устройстве.") }
                }
                if folder {
                    Section { Text("Можно выбрать общую папку iCloud Drive в «Файлах». Копии содержат историю чтения в открытом виде. Используйте личную папку.").font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }.navigationTitle("Синхронизация").navigationBarTitleDisplayMode(.inline)
        .toggleStyle(ContrastToggle(color:Accent.fill(accent),white:accent == 0))
        .onChange(of:folder) { _,_ in store.resetTarget(owner); store.run(api) }
        .onChange(of:enabled) { _,on in if on { store.run(api) } else { store.stop() } }
        .fileImporter(isPresented:$choosing,allowedContentTypes:[.folder]) { result in
            do { try pick(result.get()) } catch { notice = "Не удалось открыть папку. Выберите другую." }
        }
        .alert("Синхронизация",isPresented:Binding(get:{notice != nil},set:{if !$0 {notice = nil}})) {
            Button("Закрыть",role:.cancel) {}
        } message: { Text(notice ?? "") }
    }
}
