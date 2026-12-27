import Foundation
func number(_ value: Any?) -> Int? {
    if let n = value as? Int { return n }
    return (value as? String).flatMap(Int.init)
}

struct Edition: Identifiable {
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

struct Leaf {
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
        ratio = Double(h)/Double(w)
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
        print("Reader checks passed")
    }
}
#endif
