import Foundation

struct CatalogFilters:Hashable {
    var genres = Set<Int>()
    var types = Set<Int>()
    var status = Set<Int>()
    var anyGenre = false
    var count:Int { genres.count + types.count + status.count }
    var items:[URLQueryItem] {
        var result:[URLQueryItem] = []
        for (key,ids) in [("genres",genres),("types",types),("status",status)] {
            for id in ids.sorted() { result.append(URLQueryItem(name:key+"[]",value:String(id))) }
        }
        if genres.count > 1 { result.append(URLQueryItem(name:"genres_soft_search",value:anyGenre ? "1" : "0")) }
        return result
    }
}
struct CatalogQuery:Hashable {
    let phrase:String
    let filters:CatalogFilters
    var empty:Bool { phrase.isEmpty && filters.count == 0 }
}

struct SearchLayout {
    let count:Int
    let inset:CGFloat
    let gap:CGFloat
    let card:CGFloat
    let height:CGFloat
    static let ratio:CGFloat = 2.0 / 3.0
    init(width:CGFloat, list:Bool, accessibility:Bool, columns:Int = 3) {
        let w = max(0,width)
        if list || accessibility {
            count = 1
            inset = 16
            gap = 0
        } else {
            // Three columns on phones, extra columns only as the viewport gets wider.
            count = columns == 2 ? (w < 560 ? 2 : max(3,Int(w/220))) : (w < 560 ? 3 : max(4,Int(w/163)))
            inset = min(28,w*0.055)
            gap = min(26,w*0.060)
        }
        card = max(0,(w - 2*inset - CGFloat(count-1)*gap)/CGFloat(count))
        height = card/Self.ratio
    }
}

enum SearchText {
    static func trim(_ raw:String) -> String {
        raw.split(whereSeparator:\.isWhitespace).joined(separator:" ")
    }
    static func normalize(_ raw:String) -> String {
        trim(raw).lowercased().replacingOccurrences(of:"ё",with:"е")
    }
    static func caption(_ media:[String:Any]) -> String {
        let raw = (media["releaseDateString"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let digits = raw.prefix(while:\.isNumber)
        var year = digits.count == 4 ? String(digits) : ""
        if year.isEmpty,let n = media["releaseDate"] as? Int, (1000...9999).contains(n) { year = String(n) }
        let info = ["type","status"].compactMap { key in
            (media[key] as? [String:Any])?["label"] as? String
        }
        return ([year] + info).map(trim).filter{!$0.isEmpty}.joined(separator:", ")
    }
    static func rank(_ media:[String:Any], term:String) -> Int {
        let names = ["rus_name","name","eng_name"].compactMap { media[$0] as? String }.map(normalize)
        if names.contains(term) { return 0 }
        if names.contains(where:{$0.hasPrefix(term)}) { return 1 }
        if names.contains(where:{$0.contains(term)}) { return 2 }
        return 3
    }
    static func ranked(_ items:[[String:Any]], query:String) -> [[String:Any]] {
        let term = normalize(query)
        var buckets = Array(repeating:[[String:Any]](),count:4)
        for row in items { buckets[rank(row,term:term)].append(row) }
        return buckets.flatMap{$0}
    }
}

#if SEARCH_TESTS
@main enum SearchChecks {
    static func main() {
        let example = SearchLayout(width:706/2,list:false,accessibility:false)
        precondition(example.count == 3 && abs(2*example.card-181) < 1)
        precondition(abs(2*example.inset-39) < 1 && abs(2*example.gap-42) < 1)
        for width:CGFloat in [320,353,375,390,393,402,414,430,440,540,768,1024] {
            let g = SearchLayout(width:width,list:false,accessibility:false)
            precondition(g.count == 3 || width >= 560)
            precondition(abs(g.card*CGFloat(g.count)+g.gap*CGFloat(g.count-1)+2*g.inset-width) < 0.001)
            precondition(abs(g.height/g.card - 1.5) < 0.001)
            precondition(SearchLayout(width:width,list:true,accessibility:false).count == 1)
        }
        let test:[String:Any] = ["releaseDateString":"2019 г.","type":["label":"Маньхуа"],"status":["label":"Онгоинг"]]
        precondition(SearchText.caption(test) == "2019, Маньхуа, Онгоинг")
        precondition(SearchText.caption(["type":["label":"Манга"]]) == "Манга")
        precondition(SearchText.caption([:]).isEmpty)
        let titles = ["Тень","Мой король","Король горы","Король","Король моря"]
        let result = SearchText.ranked(titles.map{["rus_name":$0]},query:"  КОРОЛЬ  ")
        precondition(result.compactMap{$0["rus_name"] as? String} == ["Король","Король горы","Король моря","Мой король","Тень"])
        precondition(SearchText.rank(["name":"Ёж"],term:"еж") == 0)
        precondition(SearchLayout(width:393,list:false,accessibility:false,columns:2).count == 2)
        precondition(SearchLayout(width:393,list:false,accessibility:true,columns:2).count == 1)
        var filters = CatalogFilters()
        precondition(CatalogQuery(phrase:"",filters:filters).empty && filters.items.isEmpty)
        filters.genres = [69,34]; filters.types = [5]; filters.status = [2]; filters.anyGenre = true
        precondition(!CatalogQuery(phrase:"",filters:filters).empty && filters.count == 4)
        precondition(filters.items.map(\.name) == ["genres[]","genres[]","types[]","status[]","genres_soft_search"])
        precondition(filters.items.compactMap(\.value) == ["34","69","5","2","1"])
        filters.genres = []
        precondition(filters.items.count == 2)
        print("Search checks passed")
    }
}
#endif
