import SwiftUI

struct Visit:Codable, Identifiable {
    var id:String { book.id }
    let book:Book
    let edition:Edition
    let page:Int
    let date:Date
    static func key(_ owner:Int) -> String { "history.v1.\(owner)" }
    static func list(_ owner:Int) -> [Visit] {
        guard let data = UserDefaults.standard.data(forKey:key(owner)) else { return [] }
        return (try? JSONDecoder().decode([Visit].self,from:data)) ?? []
    }
    static func save(_ owner:Int, _ items:[Visit]) {
        if let data = try? JSONEncoder().encode(Array(items.prefix(150))) {
            UserDefaults.standard.set(data,forKey:key(owner))
        }
    }
    func record(_ owner:Int) {
        guard !Privacy.isOn else { return }
        Self.save(owner,[self] + Self.list(owner).filter{$0.id != id})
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
    @Published var working = false
    private var delay:Task<Void,Never>?
    private var pending:Change?
    private var blocked = false
    private var revision = 0

    func offer(_ api:Service,_ book:Book,_ mark:Binding<Mark?>,_ e:Edition,_ spot:Spot,_ count:Int, manual:Bool = false) {
        guard let owner = api.user, !Privacy.isOn, manual || Privacy.autoSync, mark.wrappedValue != nil, !blocked else { return }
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
        guard old.item != p.item || old.page != p.page else { note = nil; return }
        working = true
        note = nil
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
                if error.localizedDescription.contains("изменилась") { blocked = true }
                note = error is Problem ? error.localizedDescription : "Нет связи с MangaLib. Позиция сохранена на устройстве."
            }
        }
    }
}
