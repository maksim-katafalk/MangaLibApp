import Foundation
func number(_ value: Any?) -> Int? {
    if let n = value as? Int { return n }
    return (value as? String).flatMap(Int.init)
}

struct Edition: Identifiable, Codable {
    let id: Int
    let order: Int
    let volume: String
    let num: String
    let branch: Int?
    let team: String
    var title: String { "Том \(volume) · Глава \(num)" }
    var query: [String:String] {
        var result = ["number":num,"volume":volume]
        if let branch { result["branch_id"] = String(branch) }
        return result
    }
    static func parse(_ rows:[[String:Any]]) -> [Edition] {
        var list = [Edition]()
        var seen = Set<Int>()
        for row in rows {
            guard let order = number(row["item_number"]), let volume = row["volume"],
                  let n = row["number"], let branches = row["branches"] as? [[String:Any]] else { continue }
            for b in branches {
                guard let id = number(b["id"]), seen.insert(id).inserted else { continue }
                let team = (b["teams"] as? [[String:Any]] ?? []).compactMap{$0["name"] as? String}.joined(separator:" · ")
                list.append(Edition(id:id,order:order,volume:"\(volume)",num:"\(n)",branch:number(b["branch_id"]),team:team.isEmpty ? "Перевод #\(id)" : team))
            }
        }
        return list.sorted{$0.order < $1.order}
    }
    func neighbor(_ delta:Int, in list:[Edition]) -> Edition? {
        let next = delta > 0 ? list.first(where:{$0.order > order}) : list.last(where:{$0.order < order})
        guard let next else { return nil }
        return list.first(where:{$0.order == next.order && $0.branch == branch && (branch != nil || $0.team == team)}) ?? next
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

struct Spot: Codable {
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
#if READER_TESTS
@main enum ReaderChecks {
    static func main() {
        let v = Edition.parse([["number":"7.5","volume":"1","item_number":9,"branches":[["id":123,"branch_id":5],["id":124,"branch_id":6]]],
                               ["number":"9","volume":"1","item_number":11,"branches":[["id":125,"branch_id":6],["id":126,"branch_id":5]]],
                               ["number":"10","volume":"1","item_number":12,"branches":[["id":127]]]])
        precondition(v.count == 5 && v[0].query["number"] == "7.5")
        precondition(v[0].neighbor(1,in:v)?.id == 126 && v[2].neighbor(-1,in:v)?.id == 124)
        precondition(v[4].query["branch_id"] == nil && v[4].neighbor(1,in:v) == nil)
        let page:[String:Any] = ["id":1,"slug":1,"chapter_id":123,"url":"//manga/a/b.jpg","width":690,"height":19040]
        let image = Leaf(page,index:0,item:123)
        precondition(image?.url.absoluteString == "https://img3.cdnlibs.org/manga/a/b.jpg")
        precondition((image?.ratio ?? 0) > 27 && Leaf(page,index:0,item:124) == nil)
        precondition(Leaf.location("http://other.example/manga/") == nil)
        let key = UUID().uuidString
        Spot(123,1,1,0.42).write(key)
        Spot(124,4).write(key)
        precondition(Spot.read(key)?.item == 124 && Spot.read(key+".123")?.fraction == 0.42)
        precondition(PageRules.suspicious("Подписывайтесь на наш канал! t.me/team"))
        precondition(!PageRules.suspicious("Я переводчик. Встретимся завтра?"))
        precondition(PageRules.next(mode:0,x:0,y:344,endX:0,endY:300))
        precondition(!PageRules.next(mode:0,x:0,y:300,endX:0,endY:300))
        precondition(PageRules.next(mode:1,x:250,y:0,endX:200,endY:0))
        precondition(PageRules.next(mode:2,x:-45,y:0,endX:200,endY:0))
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
        let t = text.lowercased().replacingOccurrences(of:" ",with:"")
        let links = ["t.me/", "vk.com/", "boosty.to/", "discord.gg/", "patreon.com/", "telegram.me/", "vk.ru/"]
        let calls = ["подписывай", "подпишись", "подпишитесь", "вступай", "поддержать", "раньшевсех", "нашканал", "нашагруппа", "наборвкоманду", "нашдискорд", "промокод"]
        let credits = ["переводчик", "перевод:", "тайпсет", "клинер", "редактор:", "переводкоманды", "сканлейт", "клин:", "тайп:", "переведено"]
        let linkCount = links.filter { t.contains($0) }.count
        let creditCount = credits.filter { t.contains($0) }.count
        let call = calls.contains { t.contains($0) }
        return linkCount > 1 || (linkCount > 0 && (call || creditCount > 0)) ||
            (call && (creditCount > 0 || t.contains("телеграм") || t.contains("бусти"))) || creditCount >= 3
    }
    static func next(mode:Int,x:Double,y:Double,endX:Double,endY:Double) -> Bool {
        switch mode {
        case 0: return y - max(0,endY) >= 44
        case 1: return x - max(0,endX) >= 44
        default: return x <= -44
        }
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
