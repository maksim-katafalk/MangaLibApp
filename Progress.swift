import SwiftUI

struct Visit:Equatable,Codable, Identifiable {
    var id:String { book.id }
    let book:Book
    let edition:Edition
    let page:Int
    let date:Date
    static func key(_ owner:Int) -> String { "history.v1.\(owner)" }
    static func decodeHistory(_ data:Data?) -> [Visit] {
        guard let data else { return [] }
        return (try? JSONDecoder().decode([Visit].self,from:data)) ?? []
    }
    static func list(_ owner:Int) -> [Visit] {
        decodeHistory(UserDefaults.standard.data(forKey:key(owner)))
    }
    func prepending(to data:Data?) -> Data? {
        let rows = Self.decodeHistory(data).filter { $0.id != id }
        return try? JSONEncoder().encode([self] + Array(rows.prefix(149)))
    }
    static func save(_ owner:Int, _ items:[Visit]) {
        if let data = try? JSONEncoder().encode(Array(items.prefix(150))) {
            UserDefaults.standard.set(data,forKey:key(owner))
        }
    }
    func record(_ owner:Int) {
        guard !Privacy.isOn else { return }
        let history = Self.key(owner)
        if let updated = prepending(to:UserDefaults.standard.data(forKey:history)) {
            UserDefaults.standard.set(updated,forKey:history)
        }
    }
    static func erase(_ owner:Int, book:String? = nil) {
        let prefix = "place.\(owner)." + (book ?? "")
        for key in UserDefaults.standard.dictionaryRepresentation().keys where
          book == nil ? key.hasPrefix(prefix) : (key == prefix || key.hasPrefix(prefix+".")) {
            UserDefaults.standard.removeObject(forKey:key)
        }
        save(owner,book == nil ? [] : list(owner).filter{$0.id != book})
    }
}

@MainActor final class ProgressWriter:ObservableObject {
    struct Change {
        let owner:Int
        let chapter:Chapter
        let spot:Spot
        let manual:Bool
    }
    @Published var note:String?
    private var working = false
    private var delay:Task<Void,Never>?
    private var pending:Change?
    private var blocked = false
    private var revision = 0

    func offer(_ api:Service,_ book:Book,_ mark:Binding<Mark?>,_ e:Edition,_ spot:Spot,_ count:Int, manual:Bool = false) {
        guard let owner = api.user, !Privacy.isOn, manual || Privacy.autoSync, (mark.wrappedValue?.status ?? 0) > 0, !blocked else { return }
        pending = Change(owner:owner,chapter:Chapter(title:e.title,order:e.order,count:count),spot:spot,manual:manual)
        delay?.cancel()
        revision += 1
        if manual { flush(api,book,mark); return }
        let ticket = revision
        delay = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(1250))
            guard !Task.isCancelled, self?.revision == ticket else { return }
            self?.flush(api,book,mark)
        }
    }
    func flush(_ api:Service,_ book:Book,_ mark:Binding<Mark?>) {
        guard !working, !blocked, let change = pending, let old = mark.wrappedValue else { return }
        pending = nil
        guard api.user == change.owner, !Privacy.isOn, change.manual || Privacy.autoSync else { return }
        let p = change.spot
        guard old.item != p.item || old.page != p.page else { if note != nil { note = nil }; return }
        working = true
        if note != nil { note = nil }
        Task {
            defer {
                working = false
                if pending != nil { flush(api,book,mark) }
            }
            do {
                let fresh = try await api.update(book,from:old,chapter:change.chapter,to:p.page,item:p.item)
                guard api.user == change.owner else { return }
                mark.wrappedValue = fresh
                if let i = api.books.firstIndex(where:{$0.id == book.id}) { api.books[i].page = p.page }
                if change.manual { note = "Сохранено на MangaLib" }
            } catch {
                EventLog.shared.write(.sync,"Не удалось сохранить позицию",error:error)
                if error.localizedDescription.contains("изменилась") { blocked = true }
                note = error is Problem ? error.localizedDescription : "Нет связи с MangaLib. Позиция сохранена на устройстве."
            }
        }
    }
}

// Only an already verified MangaLib bookmark can be updated after offline reading.
struct DeferredPosition:Codable {
    let owner:Int
    let book:Book
    let edition:Edition
    let pages:Int
    let spot:Spot
    let baseline:Mark
    let revision:UUID
    var key:String { "place.\(owner).\(book.id)" }
}

@MainActor final class OfflineSync:ObservableObject {
    static let shared = OfflineSync()
    @Published var entries:[DeferredPosition] = [] {
        didSet {
            if let bytes = try? JSONEncoder().encode(entries) {
                UserDefaults.standard.set(bytes,forKey:"pendingPositions.v1")
            }
        }
    }
    private var running = false
    init() {
        if let data = UserDefaults.standard.data(forKey:"pendingPositions.v1") {
            entries = (try? JSONDecoder().decode([DeferredPosition].self,from:data)) ?? []
        }
    }
    func forget(_ owner:Int,_ id:String? = nil) {
        if entries.contains(where:{$0.owner == owner && (id == nil || $0.book.id == id)}) {
            entries.removeAll{$0.owner == owner && (id == nil || $0.book.id == id)}
        }
    }
    func record(_ owner:Int,_ book:Book,_ edition:Edition,_ p:Spot,_ baseline:Mark?,_ count:Int) {
        guard owner > 0, Privacy.autoSync, let baseline,baseline.status > 0 else { return }
        forget(owner,book.id)
        guard p.item != baseline.item || p.page != baseline.page else { return }
        entries.append(DeferredPosition(owner:owner,book:book,edition:edition,pages:count,spot:p,baseline:baseline,revision:UUID()))
    }
    func drain(_ api:Service) async {
        guard !running, Privacy.autoSync, let uid = api.user else { return }
        running = true
        defer { running = false }
        for item in entries where item.owner == uid {
            guard api.user == uid, Privacy.autoSync, !Task.isCancelled else { return }
            let valid = { [self] in
                let latest = Spot.read(item.key)
                return Privacy.autoSync && api.user == uid && latest?.item == item.spot.item && latest?.page == item.spot.page &&
                    entries.contains(where:{$0.revision == item.revision})
            }
            guard valid() else { entries.removeAll{$0.revision == item.revision}; continue }
            do {
                let current = try await api.mark(item.book)
                guard valid() else { continue }
                if current != item.baseline {
                    if current.item != item.spot.item || current.page != item.spot.page {
                        api.warning = "Закладка «\(item.book.title)» изменилась на сайте. Локальная позиция сохранена отдельно."
                    }
                } else {
                    let info = Chapter(title:item.edition.title,order:item.edition.order,count:item.pages)
                    let saved = try await api.update(item.book,from:current,chapter:info,to:item.spot.page,item:item.spot.item,valid:valid)
                    if api.user == uid, let i = api.books.firstIndex(where:{$0.id == item.book.id}) { api.books[i].page = saved.page }
                }
                entries.removeAll{$0.revision == item.revision}
            } catch { EventLog.shared.write(.sync,"Ошибка отправки офлайн-прогресса",error:error); if error is URLError { return } }
        }
    }
}
