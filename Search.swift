import SwiftUI

private struct SearchHit:Identifiable {
    let book:Book
    let caption:String
    var id:String { book.id }
    init?(_ media:Object) {
        guard let entry = Book(["media":media]) else { return nil }
        book = entry
        caption = SearchText.caption(media)
    }
}

private struct SearchPage {
    let hits:[SearchHit]
    let hasMore:Bool
}

private extension Service {
    func matches(_ text:String, page:Int) async throws -> SearchPage {
        let reply = try await request("/manga",query:["site_id[]":"1","q":text,"page":String(page)],auth:false)
        guard let rows = reply["data"] as? [Object] else { throw Problem("Не удалось прочитать результаты поиска.") }
        let sorted = SearchText.ranked(rows,query:text)
        var ids = Set<String>()
        let hits = sorted.compactMap(SearchHit.init).filter{ids.insert($0.id).inserted}
        let next = (reply["links"] as? Object)?["next"] as? String
        return SearchPage(hits:hits,hasMore:!hits.isEmpty && !(next ?? "").isEmpty)
    }
}

private struct SearchPoster:View {
    let hit:SearchHit
    @ScaledMetric(relativeTo:.caption) private var titleSize:CGFloat = 12.5
    @ScaledMetric(relativeTo:.caption2) private var detailSize:CGFloat = 11
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            Color(uiColor:.secondarySystemBackground)
                .aspectRatio(SearchLayout.ratio,contentMode:.fit)
                .overlay { BookCover(url:hit.book.cover) }
                .clipShape(RoundedRectangle(cornerRadius:10,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:10,style:.continuous).strokeBorder(.primary.opacity(0.09),lineWidth:0.7))
                .accessibilityHidden(true)
            Text(verbatim:hit.book.title)
                .font(.system(size:titleSize,weight:.semibold))
                .lineLimit(2).fixedSize(horizontal:false,vertical:true)
                .foregroundStyle(Color.primary).padding(.top,7)
            if !hit.caption.isEmpty {
                Text(verbatim:hit.caption)
                    .font(.system(size:detailSize)).foregroundStyle(Color.secondary)
                    .lineLimit(1).padding(.top,1)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth:.infinity,alignment:.topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children:.combine)
    }
}

struct CatalogSearch:View {
    @EnvironmentObject private var api:Service
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("searchList") private var rows = false
    @FocusState private var focused:Bool
    @AppStorage("searchColumns") private var columns = 3
    @State private var query = ""
    @State private var hits:[SearchHit] = []
    @State private var selected:Book?
    @State private var loading = false
    @State private var errorText:String?
    @State private var suggested:String?
    @State private var retry = 0
    @State private var nextPage:Int?
    @State private var pageFailure = false
    @State private var loadedQuery = ""
    private var phrase:String { SearchText.trim(query) }
    private var list:Bool { rows || typeSize.isAccessibilitySize }
    private var compact:Bool { !focused && !phrase.isEmpty }

    var body:some View {
        VStack(spacing:0) {
            header
            GeometryReader { proxy in
                let layout = SearchLayout(width:proxy.size.width,list:rows,accessibility:typeSize.isAccessibilitySize,columns:columns)
                results(layout)
            }
        }
        .background(Color(uiColor:.systemBackground).ignoresSafeArea())
        .task(id:"\(retry).\(phrase)") { await search(phrase) }
        .onAppear { if phrase.isEmpty { focused = true } }
        .sheet(item:$selected) { Contents(book:$0) }
    }

    private var header:some View {
        ZStack {
            HStack(spacing:8) {
                HStack(spacing:8) {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("Название или его часть",text:$query)
                        .focused($focused)
                        .submitLabel(.search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { focused = false }
                    if !query.isEmpty {
                        Button { query = ""; focused = true } label: {
                            Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                        }.accessibilityLabel("Очистить запрос")
                    }
                }
                .padding(.horizontal,13).frame(minHeight:42)
                .background(.thinMaterial,in:Capsule())
                Menu {
                    Picker("Отображение поиска",selection:Binding(get:{rows ? 1 : columns},set:{ n in
                        if n != 1 { columns = n }
                        rows = n == 1
                    })) {
                        Text("2 столбца").tag(2)
                        Text("3 столбца").tag(3)
                        Text("Список").tag(1)
                    }
                } label: {
                    Image(systemName:rows ? "list.bullet" : (columns == 2 ? "square.grid.2x2" : "square.grid.3x3"))
                        .font(.system(size:18,weight:.medium)).frame(width:44,height:44)
                }.accessibilityLabel("Отображение поиска")
            }
            .opacity(compact ? 0 : 1)
            .allowsHitTesting(!compact)
            .accessibilityHidden(compact)
            if compact {
                Button { focused = true } label: {
                    Text(verbatim:phrase).font(.system(.subheadline,weight:.semibold))
                        .lineLimit(1).foregroundStyle(Color.primary)
                        .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
                }.padding(.horizontal,50).accessibilityHint("Изменить запрос")
                HStack {
                    Button { query = ""; focused = true } label: {
                        Image(systemName:"chevron.left").font(.system(size:18,weight:.semibold))
                            .foregroundStyle(.tint).frame(width:40,height:40)
                            .background(.thinMaterial,in:Circle())
                            .overlay(Circle().strokeBorder(.primary.opacity(0.13),lineWidth:0.7))
                            .frame(width:44,height:44)
                    }.accessibilityLabel("К новому поиску")
                    Spacer()
                }
            }
        }
        .padding(.horizontal,16).padding(.bottom,5)
    }

    private func results(_ layout:SearchLayout) -> some View {
        ScrollView {
            if let suggested, !loading {
                Text("Похожие результаты по запросу «\(suggested)»")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal).padding(.top,4)
            }
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:0),spacing:layout.gap,alignment:.topLeading),count:layout.count),
                      alignment:.leading,spacing:list ? 16 : 11) {
                ForEach(hits) { hit in
                    Button { focused = false; selected = hit.book } label: {
                        if list { BookLine(book:hit.book,detail:hit.caption) }
                        else { SearchPoster(hit:hit) }
                    }.buttonStyle(.plain)
                }
                if let page = nextPage, loadedQuery == phrase, !loading {
                    if pageFailure {
                        Button("Повторить") { pageFailure = false }.font(.caption).frame(height:44)
                    } else {
                        ProgressView().frame(maxWidth:.infinity,minHeight:48)
                            .task(id:"\(phrase).\(page)") { await append(page,term:phrase) }
                    }
                }
            }
            .padding(.horizontal,layout.inset)
            .padding(.top,10).padding(.bottom,24)
        }
        .id(phrase)
        .scrollDismissesKeyboard(.immediately)
        .onScrollPhaseChange { _,phase in
            if phase == .interacting && !phrase.isEmpty { focused = false }
        }
        .overlay {
            if phrase.isEmpty {
                ContentUnavailableView("Поиск по MangaLib",systemImage:"magnifyingglass",description:Text("Введите часть названия на русском или английском"))
            } else if loading || loadedQuery != phrase {
                ProgressView()
            } else if let errorText {
                ContentUnavailableView { Label("Поиск недоступен",systemImage:"wifi.exclamationmark") } description: { Text(errorText) } actions: { Button("Повторить") { retry += 1 } }
            } else if hits.isEmpty {
                ContentUnavailableView("Ничего не найдено",systemImage:"magnifyingglass",description:Text("Попробуйте сократить запрос"))
            }
        }
    }

    private func search(_ term:String) async {
        if loadedQuery == term, !hits.isEmpty, !loading { return }
        loading = !term.isEmpty
        errorText = nil
        hits = []
        suggested = nil
        nextPage = nil
        pageFailure = false
        guard !term.isEmpty else { loadedQuery = ""; return }
        do {
            try await Task.sleep(for:.milliseconds(240))
            var answer = try await api.matches(term,page:1)
            var hint:String?
            if answer.hits.isEmpty && term.count >= 4 {
                let parts = term.split(separator:" ")
                let shorter = parts.count > 1 ? parts.dropLast().joined(separator:" ") : String(term.dropLast())
                try Task.checkCancellation()
                answer = try await api.matches(shorter,page:1)
                if !answer.hits.isEmpty { hint = shorter }
            }
            try Task.checkCancellation()
            guard term == phrase else { return }
            hits = answer.hits
            suggested = hint
            nextPage = answer.hasMore ? 2 : nil
        } catch {
            guard !Task.isCancelled, term == phrase else { return }
            errorText = error.localizedDescription
        }
        loadedQuery = term
        loading = false
    }

    private func append(_ page:Int,term:String) async {
        do {
            let answer = try await api.matches(suggested ?? term,page:page)
            try Task.checkCancellation()
            guard loadedQuery == term, term == phrase, nextPage == page else { return }
            let seen = Set(hits.map(\.id))
            let incoming = answer.hits.filter{!seen.contains($0.id)}
            hits.append(contentsOf:incoming)
            nextPage = answer.hasMore && !incoming.isEmpty ? page+1 : nil
        } catch {
            if !Task.isCancelled, term == phrase, nextPage == page { pageFailure = true }
        }
    }
}
