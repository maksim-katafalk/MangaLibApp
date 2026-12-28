import SwiftUI

struct Bulletin:Identifiable,Codable {
    let id:Int
    let title:String
    let excerpt:String
    let date:Date?
    let slug:String
    var link:URL { URL(string:"https://mangalib.org/ru/news/")!.appendingPathComponent(slug) }
    init?(_ row:Object) {
        guard let id = number(row["id"]),let slug = row["slug_url"] as? String,
              slug.hasPrefix("\(id)--"),!slug.contains("/"),let title = row["title"] as? String,
              (row["type"] as? Object)?["id"] as? String == "news" else { return nil }
        self.id = id
        self.slug = slug
        self.title = title
        excerpt = row["excerpt"] as? String ?? ""
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let created = row["created_at"] as? String ?? ""
        date = iso.date(from:created) ?? ISO8601DateFormatter().date(from:created)
    }
}

@MainActor final class BulletinStore:ObservableObject {
    @Published var entries = (try? JSONDecoder().decode([Bulletin].self,from:UserDefaults.standard.data(forKey:"site.news") ?? Data())) ?? []
    @Published var errorText:String?
    @Published var busy = false
    private var request = 0
    func refresh(_ api:Service) async {
        request += 1
        let token = request
        let revision = api.network.revision
        busy = false
        errorText = nil
        guard api.online == true else { return }
        busy = true
        defer { if token == request { busy = false } }
        do {
            let response = try await api.request("/news",query:["page":"1","type[]":"news"],auth:false)
            guard !Task.isCancelled,token == request,api.network.accepts(revision) else { return }
            var seen = Set<Int>()
            let items = (response["data"] as? [Object] ?? []).compactMap(Bulletin.init).filter{seen.insert($0.id).inserted}
            guard !items.isEmpty else { throw Problem("Пока нет новостей сайта.") }
            entries = items
            if !Privacy.isOn,let data = try? JSONEncoder().encode(items) {
                UserDefaults.standard.set(data,forKey:"site.news")
            }
        } catch {
            if !Task.isCancelled,token == request,api.network.accepts(revision) { errorText = api.explain(error) }
        }
    }
}

struct BulletinList:View {
    @EnvironmentObject private var api:Service
    @ObservedObject var store:BulletinStore
    @State private var selected:Bulletin?
    var body:some View {
        List {
            if api.online == false { Label(ConnectionNotice.offline,systemImage:"wifi.slash").font(.footnote) }
            else if let problem = store.errorText {
                Text(problem)
                Button("Повторить") { Task { await store.refresh(api) } }
            } else if store.busy && store.entries.isEmpty { ProgressView() }
            ForEach(store.entries) { item in
                Button { selected = item } label: {
                    VStack(alignment:.leading,spacing:7) {
                        if let date = item.date { Text(date,style:.date).font(.caption).foregroundStyle(.tint) }
                        Text(item.title).font(.headline).foregroundStyle(.primary)
                        if !item.excerpt.isEmpty { Text(item.excerpt).lineLimit(5).font(.subheadline).foregroundStyle(.secondary) }
                        if api.online == true { Label("Читать на MangaLib",systemImage:"arrow.up.right").font(.footnote) }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,6).contentShape(Rectangle())
                }.buttonStyle(.borderless).disabled(api.online != true)
            }
        }.oledSurface().navigationTitle("Новости сайта")
        .refreshable { await store.refresh(api) }
        .task(id:api.network.revision) { if !store.busy { await store.refresh(api) } }
        .fullScreenCover(item:$selected) { article in InAppSafari(url:article.link).ignoresSafeArea() }
    }
}

extension TitleInfo {
    static func cached(_ id:String) -> TitleInfo? {
        guard let data = UserDefaults.standard.data(forKey:"title.card."+id) else { return nil }
        return try? JSONDecoder().decode(TitleInfo.self,from:data)
    }
    func save(_ id:String) {
        guard !Privacy.isOn, let data = try? JSONEncoder().encode(self), data.count < 65536 else { return }
        let d = UserDefaults.standard
        var recent = d.stringArray(forKey:"title.recentCards") ?? []
        recent.removeAll{$0 == id}
        recent.insert(id,at:0)
        while recent.count > 80 { d.removeObject(forKey:"title.card."+recent.removeLast()) }
        d.set(recent,forKey:"title.recentCards")
        d.set(data,forKey:"title.card."+id)
    }
    @MainActor static func fetch(_ api:Service,_ book:Book) async -> TitleInfo? {
        let ticket = api.network.revision
        guard api.network.accepts(ticket) else { return nil }
        let fields = ["summary","authors","genres","rate","releaseDate","chap_count","background"]
        let persist = !Privacy.isOn
        guard let response = try? await api.request("/manga/"+book.id,auth:false,fields:fields),
              let data = response["data"] as? Object,!Task.isCancelled,api.network.accepts(ticket) else { return nil }
        let info = TitleInfo(data)
        if persist { info.save(book.id) }
        return info
    }
}

private struct FeatureCard:View {
    let book:Book
    let focused:Bool
    @EnvironmentObject private var api:Service
    @AppStorage("accent") private var accent = Accent.standard
    @State private var info:TitleInfo?
    @State private var art:UIImage?
    private var caption:String {
        var items = [String]()
        if let rating = info?.rating ?? book.score { items.append("★ "+rating) }
        if let genres = info?.genres,!genres.isEmpty { items += genres.components(separatedBy:" · ").prefix(2) }
        if items.isEmpty,let kind = book.kind { items.append(kind) }
        return items.joined(separator:" · ")
    }
    var body:some View {
        ZStack(alignment:.bottomLeading) {
            GeometryReader { geo in
                Group {
                    if let art { Image(uiImage:art).resizable().scaledToFill() }
                    else { BookCover(url:book.cover).blur(radius:4).scaleEffect(1.05) }
                }.frame(width:geo.size.width,height:geo.size.height).clipped()
            }
            LinearGradient(colors:[.clear,.black.opacity(0.26),.black.opacity(0.92)],startPoint:.top,endPoint:.bottom)
            HStack(alignment:.bottom,spacing:12) {
                BookCover(url:book.cover).frame(width:82,height:120).clipShape(RoundedRectangle(cornerRadius:9))
                    .overlay(RoundedRectangle(cornerRadius:9).stroke(.white.opacity(0.18),lineWidth:1))
                VStack(alignment:.leading,spacing:5) {
                    Text(info?.status ?? book.state ?? "Топ месяца").font(.caption.bold())
                        .foregroundStyle(Accent.fill(accent)).shadow(color:.black,radius:3)
                    Text(book.title).font(.title3.bold()).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.8)
                    if !caption.isEmpty { Text(caption).font(.caption).foregroundStyle(.white.opacity(0.9)).lineLimit(2) }
                }.multilineTextAlignment(.leading)
            }.padding(14).padding(.bottom,12)
        }.clipShape(RoundedRectangle(cornerRadius:16,style:.continuous)).contentShape(Rectangle())
        .task(id:"\(book.id).\(focused).\(api.network.revision)") {
            info = TitleInfo.cached(book.id)
            guard focused else { return }
            if api.online == true,let fresh = await TitleInfo.fetch(api,book) { info = fresh }
            guard !Task.isCancelled, let url = info?.banner, Pool.group(url) == .covers else { return }
            if let image = try? await Artwork.image(url,width:1000,coverOnline:api.online == true),!Task.isCancelled { art = image }
        }
    }
}
struct FeatureRail:View {
    let books:[Book]
    @Binding var selected:Book?
    @State private var index = 0
    @Environment(\.dynamicTypeSize) private var size
    var body:some View {
        TabView(selection:$index) {
            ForEach(books.indices,id:\.self) { i in
                Button { selected = books[i] } label: {
                    FeatureCard(book:books[i],focused:index == i).id(books[i].id)
                }.buttonStyle(.plain).padding(.horizontal,16).tag(i)
            }
        }.tabViewStyle(.page(indexDisplayMode:.never))
        .frame(height:size.isAccessibilitySize ? 336 : 248)
        .overlay(alignment:.bottom) {
            HStack(spacing:5) {
                ForEach(books.indices,id:\.self) { i in
                    Capsule().fill(.white.opacity(index == i ? 1 : 0.46)).frame(width:index == i ? 15 : 5,height:5)
                }
            }.padding(.bottom,9).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onChange(of:books.map(\.id)) { _,_ in if !books.indices.contains(index) { index = 0 } }
    }
}
