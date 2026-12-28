import Foundation
func number(_ value: Any?) -> Int? {
    if let n = value as? Int { return n }
    return (value as? String).flatMap(Int.init)
}

struct Edition: Equatable,Identifiable, Codable {
    let id: Int
    let order: Int
    let volume: String
    let num: String
    let branch: Int?
    var team: String
    var caption:String? = nil
    var published:String? = nil
    var inferred:Bool? = nil
    var lineTitle:String {
        guard let caption, !caption.isEmpty else { return title }
        return title + " — " + caption
    }
    var anonymous:Bool { team.hasPrefix("Перевод #") || team.isEmpty }
    var translatorID:String {
        if !anonymous { return "team."+team.lowercased() }
        if let branch,branch > 0 { return "branch.\(branch)" }
        return "anonymous"
    }
    var displayTeam:String {
        if !anonymous { return team }
        if let branch,branch > 0 { return "Ветка №\(branch)" }
        return "Без команды"
    }
    var subtitle:String {
        guard let published else { return displayTeam }
        let pieces = published.prefix(10).split(separator:"-")
        if pieces.count != 3 { return displayTeam }
        return pieces.reversed().joined(separator:".") + " · " + displayTeam
    }
    var title: String { "Том \(volume) · Глава \(num)" }
    var query: [String:String] {
        var result = ["number":num,"volume":volume]
        if let branch { result["branch_id"] = String(branch) }
        return result
    }
    static func unpack(_ data:Any?) -> [[String:Any]]? {
        if let rows = data as? [[String:Any]] { return rows }
        if let block = data as? [String:Any] {
            for key in ["chapters","items","data"] {
                if let rows = block[key] as? [[String:Any]] { return rows }
            }
        }
        return nil
    }
    static func parse(_ rows:[[String:Any]]) -> [Edition] {
        func string(_ v:Any?) -> String? {
            let text = (v as? String ?? (v as? NSNumber)?.stringValue ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        var list = [Edition]()
        var seen = Set<Int>()
        for (index,row) in rows.enumerated() {
            guard let num = string(row["number"]) ?? string(row["number_secondary"]) else { continue }
            let order = number(row["item_number"])
            let volume = string(row["volume"]) ?? "1"
            let variants = unpack(row["branches"]) ?? []
            let branches = variants.isEmpty ? [row] : variants
            for b in branches {
                guard let id = number(b["id"]) ?? number(b["chapter_id"]), id > 0,seen.insert(id).inserted else { continue }
                let teams = (b["teams"] ?? row["teams"]) as? [[String:Any]] ?? []
                let team = teams.compactMap{string($0["name"])}.joined(separator:" · ")
                let name = string(b["name"]) ?? string(row["name"])
                let published = string(b["created_at"]) ?? string(row["created_at"])
                list.append(Edition(id:id,order:order ?? number(row["index"]) ?? index+1,
                    volume:volume,num:num,branch:number(b["branch_id"]) ?? number(row["branch_id"]),
                    team:team.isEmpty ? "Перевод #\(id)" : team,caption:name,published:published,inferred:order == nil))
            }
        }
        // A team may be omitted on some rows of an otherwise named branch.
        var names = [Int:Set<String>]()
        for entry in list where !entry.anonymous {
            if let branch = entry.branch,branch > 0 { names[branch,default:[]].insert(entry.team) }
        }
        for i in list.indices where list[i].anonymous {
            if let branch = list[i].branch,let labels = names[branch],labels.count == 1,let name = labels.first {
                list[i].team = name
            }
        }
        return list.sorted{$0.order < $1.order}
    }
    static func preferred(_ list:[Edition], matching match:Edition? = nil) -> [Edition] {
        var selected:[Int:Edition] = [:]
        for e in list {
            if selected[e.order] == nil || (match != nil && (match?.id == e.id ||
              (match?.branch != nil ? match?.branch == e.branch : match?.team == e.team))) { selected[e.order] = e }
        }
        return selected.values.sorted{$0.order < $1.order}
    }
    func neighbor(_ delta:Int, in list:[Edition]) -> Edition? {
        let next = delta > 0 ? list.first(where:{$0.order > order}) : list.last(where:{$0.order < order})
        guard let next else { return nil }
        return list.first(where:{$0.order == next.order && $0.branch == branch && (branch != nil || $0.team == team)}) ?? next
    }
}

struct TranslationGroup:Identifiable {
    let id:String
    let label:String
    let count:Int
    let latest:Int
    static func groups(_ entries:[Edition]) -> [Self] {
        let map = Dictionary(grouping:entries,by:\.translatorID)
        return map.compactMap { key,rows -> Self? in
            guard let last = rows.last else { return nil }
            let name = rows.last(where:{!$0.anonymous})?.team ?? last.displayTeam
            return Self(id:key,label:name,count:Set(rows.map(\.order)).count,latest:last.order)
        }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.latest != $1.latest { return $0.latest > $1.latest }
            return $0.id < $1.id
        }
    }
    static func selection(_ entries:[Edition],groups:[Self],chosen:Set<String>,resume:[Int]) -> Set<String> {
        let ids = Set(groups.map(\.id))
        if chosen.contains("*") { return ids }
        let matches = ids.intersection(chosen)
        if !matches.isEmpty { return matches }
        guard let first = groups.first else { return [] }
        let tied = Set(groups.prefix { $0.count == first.count }.map(\.id))
        for item in resume where tied.count > 1 {
            if let row = entries.first(where:{$0.id == item}), tied.contains(row.translatorID) {
                return [row.translatorID]
            }
        }
        return [first.id]
    }

    // One rendition per site position, including extras and decimal chapters.
    // Rankings are global, so a substitute never displaces the preferred team later.
    static func automatic(_ entries:[Edition], groups:[Self], preferred:String?) -> [Edition] {
        let rank = Dictionary(uniqueKeysWithValues:groups.enumerated().map { ($0.element.id,$0.offset+1) })
        var best = [Int:(priority:Int,entry:Edition)]()
        for row in entries {
            let team = row.translatorID
            let priority = team == preferred ? 0 : (rank[team] ?? Int.max)
            if let current = best[row.order], current.priority <= priority { continue }
            best[row.order] = (priority,row)
        }
        return best.keys.sorted().compactMap { best[$0]?.entry }
    }
}

struct Leaf: Codable {
    let page:Int
    let id:Int
    let url:URL
    let ratio:Double
    init?(_ row:[String:Any], index:Int, item:Int) {
        guard number(row["chapter_id"]) == item, number(row["slug"]) == index+1,
              let id = number(row["id"]), let w = number(row["width"]), let h = number(row["height"]),
              w > 0, h > 0, let path = row["url"] as? String,
              let url = Self.location(path) else { return nil }
        self.id = id
        self.url = url
        self.page = index+1
        ratio = Double(h)/Double(w)
    }
    init(copy:Leaf,url:URL) {
        page = copy.page
        id = copy.id
        ratio = copy.ratio
        self.url = url
    }
    static func location(_ path:String) -> URL? {
        let relative = String(path.drop(while:{$0 == "/"}))
        let target = relative.hasPrefix("manga/") ? "https://img3.cdnlibs.org/"+relative : path
        guard let u = URL(string:target), u.scheme == "https", u.user == nil, u.password == nil, u.port == nil,
              ["img3.cdnlibs.org","img2.imglib.info","img3.cdnrulib.link"].contains(u.host ?? ""),
              u.standardized.path.hasPrefix("/manga/") else { return nil }
        return u
    }
}

struct Spot: Equatable,Codable {
    let item:Int
    let page:Int
    let leaf:Int?
    let fraction:Double
    init(_ item:Int, _ page:Int, _ leaf:Int? = nil, _ fraction:Double = 0) {
        self.item = item
        self.page = page
        self.leaf = leaf
        self.fraction = fraction
    }
    static func landing(_ item:Int,pages:[Leaf],backward:Bool,initial:Spot?) -> Spot {
        if backward,let last = pages.last { return Spot(item,last.page,last.id,1) }
        return initial ?? Spot(item,1)
    }
    func write(_ key:String) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data,forKey:key)
            UserDefaults.standard.set(data,forKey:key+".\(item)")
        }
    }
    static func read(_ key:String) -> Spot? {
        guard let data = UserDefaults.standard.data(forKey:key) else { return nil }
        return try? JSONDecoder().decode(Self.self,from:data)
    }
}
enum ReaderEdges {
    static func step(_ x:Double) -> Int { x < 0.25 ? -1 : (x > 0.75 ? 1 : 0) }
}

#if READER_TESTS
@main enum ReaderChecks {
    static func main() {
        precondition([0.0,0.24,0.25,0.5,0.75,0.76,1].map(ReaderEdges.step) == [-1,-1,0,0,0,1,1])
        let v = Edition.parse([["number":"7.5","volume":"1","item_number":9,"branches":[["id":123,"branch_id":5],["id":124,"branch_id":6]]],
                               ["number":"9","volume":"1","item_number":11,"branches":[["id":125,"branch_id":6],["id":126,"branch_id":5]]],
                               ["number":"10","volume":"1","item_number":12,"branches":[["id":127]]]])
        let named = Edition.parse([["number":"1","branches":[["id":17,"branch_id":5,"teams":[["name":"Team"]]]]],["number":"2","branches":[["id":18,"branch_id":5]]]])
        precondition(named.count == 2 && named[1].team == "Team" && TranslationGroup.groups(named).count == 1)
        let groups = TranslationGroup.groups(v)
        precondition(groups.count == 3 && groups[0].count == 2)
        precondition(TranslationGroup.selection(v,groups:groups,chosen:[],resume:[]) == [groups[0].id])
        precondition(TranslationGroup.selection(v,groups:groups,chosen:["old"],resume:[124]) == ["branch.6"])
        precondition(TranslationGroup.selection(v,groups:groups,chosen:["branch.5","branch.6"],resume:[127]).count == 2)
        precondition(TranslationGroup.selection(v,groups:groups,chosen:["*"],resume:[]).count == 3)
        precondition(TranslationGroup.automatic(v,groups:groups,preferred:"branch.6").map(\.id) == [124,125,127])
        // Regression: a saved page from a short run must not restrict the rest of the table.
        let counts = [17,39,88,130]
        let mix = counts.enumerated().flatMap { team,total in
            (0..<total).map { i in
                let pos = counts.prefix(team).reduce(0,+)+i+1
                return Edition(id:pos,order:pos,volume:"1",num:String(pos),branch:nil,team:"t\(team)")
            }
        }
        var variants = mix
        for id in 500...640 {
            variants.append(Edition(id:id,order:200,volume:"1",num:"200",branch:nil,team:"t0"))
        }
        let ranked = TranslationGroup.groups(variants)
        let favorite = TranslationGroup.selection(variants,groups:ranked,chosen:[],resume:[1])
        precondition(favorite == ["team.t3"] && ranked.first?.count == 130)
        let full = TranslationGroup.automatic(variants,groups:ranked,preferred:favorite.first)
        precondition(full.map(\.id) == Array(1...274) && full[199].team == "t3")
        precondition(TranslationGroup.selection(variants,groups:ranked,chosen:["team.t1"],resume:[1]) == ["team.t1"])
        precondition(PageRules.previous(atStart:true,dx:10,dy:85))
        precondition(!PageRules.previous(atStart:false,dx:10,dy:85))
        precondition(!PageRules.previous(atStart:true,dx:75,dy:85))
        precondition(!PageRules.previous(atStart:true,dx:10,dy:45))
        precondition(v.count == 5 && v[0].query["number"] == "7.5")
        precondition(v[0].neighbor(1,in:v)?.id == 126 && v[2].neighbor(-1,in:v)?.id == 124)
        precondition(v[4].query["branch_id"] == nil && v[4].neighbor(1,in:v) == nil)
        let page:[String:Any] = ["id":1,"slug":1,"chapter_id":123,"url":"//manga/a/b.jpg","width":690,"height":19040]
        let image = Leaf(page,index:0,item:123)
        precondition(image?.url.absoluteString == "https://img3.cdnlibs.org/manga/a/b.jpg")
        precondition((image?.ratio ?? 0) > 27 && Leaf(page,index:0,item:124) == nil)
        precondition(Leaf.location("http://other.example/manga/") == nil)
        let testPages = [image!]
        precondition(Spot.landing(123,pages:testPages,backward:true,initial:nil) == Spot(123,1,1,1))
        precondition(Spot.landing(123,pages:testPages,backward:false,initial:nil) == Spot(123,1))
        precondition(Spot.landing(123,pages:testPages,backward:false,initial:Spot(123,1,1,0.6)).fraction == 0.6)
        let key = UUID().uuidString
        Spot(123,1,1,0.42).write(key)
        Spot(124,4).write(key)
        precondition(Spot.read(key)?.item == 124 && Spot.read(key+".123")?.fraction == 0.42)
        precondition(PageRules.suspicious("Подписывайтесь на наш канал! t.me/team"))
        precondition(!PageRules.suspicious("Я переводчик. Встретимся завтра?"))
        var third = page
        third["slug"] = 3
        third["id"] = 3
        let pages = [image!,Leaf(third,index:2,item:123)!]
        precondition(PageRules.index(pages,at:2) == 1 && pages[1].page == 3)
        let stored = try! JSONEncoder().encode(pages)
        let restored = try! JSONDecoder().decode([Leaf].self,from:stored)
        precondition(restored[1].page == 3)
        UserDefaults.standard.set(true,forKey:"privateReading")
        precondition(!Privacy.autoSync)
        UserDefaults.standard.removeObject(forKey:"privateReading")
        let stats = ReadingStats(["totals":["manga_chapters":99],
           "periods":["last_7_days":["totals":["manga_chapters":"4"],"time":["manga":"15 мин"]]],
           "charts":["last_7_days":["manga":[1,0,0,2,0,1,0],"labels":["пн","вт","ср","чт","пт","сб","вс"]]]])
        precondition(stats.periods["all_time"]?.chapters == 99)
        precondition(stats.periods["last_7_days"]?.values.reduce(0,+) == 4)
        precondition(stats.periods["last_7_days"]?.time == "15 мин")
        precondition(ReadingStats([:]).periods.isEmpty)
        let flat = Edition.parse([["id":44,"volume":2,"number":"4.5","index":8,"name":"Выбор","created_at":"2026-01-03T11:00:00Z"]])
        precondition(flat.count == 1 && flat[0].inferred == true && flat[0].subtitle.hasPrefix("03.01.2026"))
        precondition(Edition.preferred(v,matching:v[1]).map(\.id) == [124,125,127])
        precondition(Edition.unpack(["items":[["id":1]]])?.count == 1 && Edition.unpack([])?.isEmpty == true)
        precondition(PageRules.suspicious("КЛИН & ТАЙП: А ПЕРЕВОД: Б БЕТА: В НАМ НУЖНЫ: КЛИНЕРЫ (ОБУЧАЕМ) ТАЙПЕРЫ ПО ПОВОДУ ВСТУПЛЕНИЯ ПИСАТЬ ВК: VK.COM/GROUP DISCORD: TINY.CC/GROUP"))
        precondition(PageRules.suspicious("HAМ HУЖHЫ KЛИHEPЫ TAЙПEPЫ OБУЧAEM"))
        precondition(PageRules.suspicious("КЛИН & ТАЙП ПЕРЕВОД БЕТА"))
        precondition(PageRules.suspicious("По поводу вступления писать VK . COM / team"))
        precondition(!PageRules.suspicious("Учитель, нам нужны новые книги. Перевод пока не готов."))
        precondition(!PageRules.suspicious("Редактор перевода пришел в клинику."))
        precondition(!PageRules.suspicious("Выбери класс бета-тестера."))
        for mode in 0...2 {
            let slots = (0...3).map{PageRules.slot($0,count:3,mode:mode,divider:true)}
            precondition(slots == (mode == 2 ? [3,2,1,0] : [0,1,2,3]))
            precondition(PageRules.slot(0,count:1,mode:mode,divider:false) == 0)
            precondition(PageRules.progress(0.25,mode:mode) == (mode == 2 ? 0.75 : 0.25))
            precondition(!PageRules.turn(mode:mode,dx:12,dy:12))
        }
        for mode in [1,2] {
            let dx:Double = mode == 1 ? 60 : -60
            precondition(PageRules.back(mode:mode,atStart:true,dx:dx,dy:4))
            precondition(!PageRules.back(mode:mode,atStart:false,dx:dx,dy:4))
            precondition(!PageRules.back(mode:mode,atStart:true,dx:-dx,dy:4))
            precondition(!PageRules.back(mode:mode,atStart:true,dx:dx,dy:100))
        }
        precondition(PageRules.turn(mode:1,dx:-40,dy:3))
        precondition(PageRules.turn(mode:2,dx:40,dy:3))
        precondition(PageRules.turn(mode:0,dx:0,dy:-40))
        precondition(!PageRules.turn(mode:2,dx:-40,dy:0))
        print("Reader checks passed")
    }
}
#endif

enum Privacy {
    static var isOn: Bool { UserDefaults.standard.bool(forKey:"privateReading") }
    static var autoSync: Bool { !isOn && !UserDefaults.standard.bool(forKey:"manualOnly") }
}

enum PageRules {
    static func suspicious(_ text:String) -> Bool {
        let compact = text.lowercased().filter { $0.isLetter || $0.isNumber }
        // Mixed Cyrillic and Latin are common in lettering and OCR, especially on black backgrounds.
        let lookalikes:[Character:Character] = ["a":"а","b":"в","c":"с","e":"е","h":"н","k":"к","m":"м","o":"о","p":"р","t":"т","x":"х","y":"у","0":"о","3":"з","й":"и","ё":"е"]
        func fold(_ value:String) -> String { String(value.map { lookalikes[$0] ?? $0 }) }
        let t = fold(compact)
        func any(_ signals:[String]) -> Bool { signals.contains { t.contains(fold($0)) } }
        let links = ["vkcom","vkru","boostyto","discordgg","discordcom","patreoncom","telegramme","tinycc"]
        let normalized = text.lowercased().filter{!$0.isWhitespace}
        let link = any(links) || normalized.contains("t.me/") || normalized.contains("tme/")
        let social = any(["дискорд","discord","телеграм","telegram","бусти","boosty","вконтакте"])
        let invite = any(["намнужны","ищемвкоманду","наборвкоманду","набираемвкоманду","вступленияписать","вступитьвкоманду","поповодувступления","обучаем","требуются"])
        let call = any(["подписывай","подпишись","подпишитесь","вступай","поддержать","раньшевсех","нашканал","нашагруппа","нашдискорд","промокод","поддержитенас","продолжениена"])
        let groups = [["клин","cleaner","клинеры","стираютбуквы","стиратьбуквы"],["тайп","typeset","вставлятьбуквы"],["перевод","сканлейт","translation","перевел"],["редактор","редактура","вычитка","корректор"],["бетаридер","бета","пруфрид","proofreader"]]
        let roles = groups.filter(any).count
        let formatted = any(["клинтайп","клинитайп","переводкоманды","надглавоиработали","работалинадглавои"]) || ["перевод:","тайп:","редактор:","клин:","бета:"].contains{normalized.contains($0)}
        return (invite && (roles >= 2 || (roles >= 1 && (link || social)))) ||
            (link && (call || roles > 0 || invite || social && any(["vkcom","tinycc"]))) ||
            (call && (social || roles > 0)) || (formatted && roles >= 3)
    }
    static func slot(_ index:Int,count:Int,mode:Int,divider:Bool) -> Int {
        mode == 2 ? count - 1 - index + (divider ? 1 : 0) : index
    }
    static func progress(_ x:Double,mode:Int) -> Double {
        max(0,min(1,mode == 2 ? 1-x : x))
    }
    static func back(mode:Int,atStart:Bool,dx:Double,dy:Double) -> Bool {
        guard atStart else { return false }
        if mode == 0 { return previous(atStart:true,dx:dx,dy:dy) }
        return turn(mode:mode,dx:-dx,dy:dy)
    }
    static func turn(mode:Int,dx:Double,dy:Double) -> Bool {
        if mode == 0 { return dy < -26 && -dy > abs(dx) }
        let distance = mode == 2 ? dx : -dx
        return distance > 26 && distance > abs(dy)
    }
    static func previous(atStart:Bool,dx:Double,dy:Double) -> Bool {
        atStart && dy >= 72 && dy > abs(dx)*1.5
    }
    static func index(_ leaves:[Leaf], at page:Int) -> Int {
        leaves.firstIndex { $0.page >= page } ?? max(0,leaves.count-1)
    }
}

struct ReadingStats {
    struct Period {
        let chapters:Int
        let time:String?
        let values:[Int]
        let labels:[String]
    }
    let periods:[String:Period]
    init(_ data:[String:Any]) {
        let totals = data["periods"] as? [String:[String:Any]] ?? [:]
        let charts = data["charts"] as? [String:[String:Any]] ?? [:]
        var result:[String:Period] = [:]
        for id in ["last_7_days","last_30_days","last_365_days","all_time"] {
            guard let item = id == "all_time" ? data : totals[id],
                  let n = number((item["totals"] as? [String:Any])?["manga_chapters"]) else { continue }
            let time = (item["time"] as? [String:Any])?["manga"] as? String
            let values = (charts[id]?["manga"] as? [Any] ?? []).map{number($0) ?? 0}
            let labels = charts[id]?["labels"] as? [String] ?? []
            result[id] = Period(chapters:n,time:time,values:values,labels:labels)
        }
        periods = result
    }
}
