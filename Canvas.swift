import SwiftUI
import ImageIO

enum Artwork {
    static let opening:NSCache<NSURL,UIImage> = {
        let cache = NSCache<NSURL,UIImage>()
        cache.countLimit = 3
        cache.totalCostLimit = 32*1024*1024
        return cache
    }()
    static let http:URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = 4
        c.timeoutIntervalForRequest = 24
        c.urlCache = nil
        c.httpCookieStorage = nil
        return URLSession(configuration:c)
    }()
    static func image(_ url:URL, width:CGFloat,coverOnline:Bool? = nil,wifiOnly:Bool = false) async throws -> UIImage {
        let bytes:Data
        if let coverOnline { bytes = try await CoverCache.shared.get(url,online:coverOnline) }
        else { bytes = try await PageBytes.shared.get(url,wifiOnly:wifiOnly) }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(bytes as CFData,nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double,
              let h = props[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 else { throw Problem("Нет изображения") }
        let scale = min(1.0,Double(width)/w,sqrt(10000000/(w*h)))
        let opts:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceShouldCacheImmediately:true,
            kCGImageSourceThumbnailMaxPixelSize:max(1,Int(min(24000,max(w,h)*scale)))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,opts as CFDictionary) else { throw Problem("Формат страницы") }
        return UIImage(cgImage:image)
    }
}
struct BookCover: View {
    let url:URL?
    @EnvironmentObject private var api:Service
    private struct CoverKey:Hashable { let url:URL?; let revision:Int }
    @State private var displayed:URL?
    @State private var image:UIImage?
    var body:some View {
        Group {
            if let image { Image(uiImage:image).resizable().scaledToFill() }
            else { Color.gray.opacity(0.18).overlay(Image(systemName:"book").foregroundStyle(.tint)) }
        }.task(id:CoverKey(url:url,revision:api.network.revision)) {
            if displayed != url { displayed = url; image = nil }
            guard image == nil, let url else { return }
            let value = try? await Artwork.image(url,width:300,coverOnline:api.online == true)
            if !Task.isCancelled && displayed == url { image = value }
        }
    }
}

private final class LeafView:UIView {
    let picture = UIImageView()
    let retry = UIButton(type:.system)
    let spinner = UIActivityIndicatorView(style:.medium)
    var work:Task<Void,Never>?
    var source:URL?
    var resolution:CGFloat = 0
    var onLoad:(()->Void)?
    override init(frame:CGRect) {
        super.init(frame:frame)
        picture.contentMode = .scaleAspectFit
        addSubview(picture)
        addSubview(spinner)
        addSubview(retry)
        retry.setTitle("Повторить загрузку",for:.normal)
        retry.addTarget(self,action:#selector(fetch),for:.touchUpInside)
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc func fetch() {
        guard let source else { return }
        let width = resolution
        retry.isHidden = true
        work?.cancel()
        if !Privacy.isOn,let image = Artwork.opening.object(forKey:source as NSURL) {
            picture.image = image
            spinner.stopAnimating()
            onLoad?()
            return
        }
        spinner.startAnimating()
        work = Task { [weak self] in
            let result:UIImage?
            do { result = try await Artwork.image(source,width:width) }
            catch {
                if !Task.isCancelled { EventLog.shared.write(.reader,"Не удалось показать страницу",error:error) }
                if !Task.isCancelled {
                    let message = (error as? URLError)?.code == .notConnectedToInternet ? "Нет сети" :
                        (source.isFileURL ? "Ошибка файла" : "Страница недоступна")
                    self?.retry.setTitle(message + " · Повторить",for:.normal)
                }
                result = nil
            }
            guard !Task.isCancelled, let self else { return }
            self.picture.image = result
            self.spinner.stopAnimating()
            self.retry.isHidden = result != nil
            self.onLoad?()
        }
    }
    func position(_ visible:CGRect) {
        if picture.frame != bounds { picture.frame = bounds }
        if picture.image != nil { return }
        let box = frame.intersection(visible)
        let y = box.isNull ? bounds.midY : box.midY-frame.minY
        spinner.center = CGPoint(x:bounds.midX,y:y)
        retry.frame = CGRect(x:0,y:y-24,width:bounds.width,height:48)
    }
}

final class ChapterCard:UIView {
    private let title = UILabel()
    var proceed:(()->Void)?
    private var info:ChapterBreak?
    private var hint:String?
    func configure(_ info:ChapterBreak,hint:String?) {
        guard self.info != info || self.hint != hint else { return }
        self.info = info
        self.hint = hint
        let body = NSMutableAttributedString(string:"")
        func part(_ text:String,_ heading:Bool) {
            body.append(NSAttributedString(string:text,attributes:[
                .font:UIFont.preferredFont(forTextStyle:heading ? .headline : .body),
                .foregroundColor:heading ? UIColor.white : UIColor(white:0.72,alpha:1)
            ]))
        }
        part("Прочитано\n",true)
        part(info.old.lineTitle+"\n\n",false)
        part("Следующая глава\n",true)
        part(info.new.lineTitle,false)
        if info.new.translatorID != info.old.translatorID { part("\n"+info.new.displayTeam,false) }
        if let hint { part("\n\n"+hint,false) }
        title.attributedText = body
        accessibilityLabel = body.string
        setNeedsLayout()
    }
    override init(frame:CGRect) {
        super.init(frame:frame)
        backgroundColor = .black
        isOpaque = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = "Перейти к главе"
        title.numberOfLines = 0
        title.adjustsFontForContentSizeCategory = true
        addSubview(title)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func accessibilityActivate() -> Bool { proceed?(); return proceed != nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        let width = min(540,max(1,bounds.width-64))
        let height = min(max(1,bounds.height-100),title.sizeThatFits(CGSize(width:width,height:CGFloat.greatestFiniteMagnitude)).height)
        title.frame = CGRect(x:(bounds.width-width)/2,y:(bounds.height-height)/2,width:width,height:height).integral
    }
}

// The identity of this scroll view is tied to the reading direction, never to the
// current chapter. Chapters and black cards are peers in the same coordinate space.
struct PageCanvas:UIViewRepresentable {
    let chapters:[ReaderChapter]
    let before:Edition?
    let after:Edition?
    let filter:Bool
    let hints:[Int:String]
    let mode:Int
    let start:Spot
    let jump:Int
    let background:UIColor
    let gap:CGFloat
    let tapEdges:Bool
    let allowDown:Bool
    let revision:Int
    let changed:(Spot,Bool)->Void
    let reachedEnd:(Edition)->Void
    let tap:()->Void
    let request:(Edition,Bool)->Void

    func makeUIView(context:Context) -> PageStrip { PageStrip(self) }
    func updateUIView(_ ui:PageStrip,context:Context) { ui.apply(self) }
    static func dismantleUIView(_ ui:PageStrip,coordinator:()) { ui.clear() }
    var signature:[ReaderChapter.Signature] { chapters.map{$0.signature(filter)} }
}

final class PageStrip:UIScrollView,UIScrollViewDelegate {
    private var model:PageCanvas
    private var lane:ReadingLane?
    private var dirty = true
    private var jumpTo:Spot?
    private var deferred:PageCanvas?
    private var active:[ReadingLane.Key:LeafView] = [:]
    private var cards:[ReadingLane.Key:ChapterCard] = [:]
    private var last:Spot?
    private var lastReady:Bool?
    private var lastEnd:Int?
    private var requested = Set<Int>()
    private var rendered:ClosedRange<Int>?
    private var layingOut = false
    private var animatingTap = false
    private var moving:Bool { isDragging || isDecelerating || animatingTap }
    private var vertical:Bool { model.mode == 0 }
    private var closed = false

    init(_ input:PageCanvas) {
        model = input
        jumpTo = input.start
        super.init(frame:.zero)
        backgroundColor = input.background
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        isPagingEnabled = !vertical
        alwaysBounceVertical = vertical
        alwaysBounceHorizontal = !vertical
        semanticContentAttribute = .forceLeftToRight
        if !vertical {
            decelerationRate = .fast
            let down = UISwipeGestureRecognizer(target:self,action:#selector(backSwipe))
            down.direction = .down
            addGestureRecognizer(down)
        }
        isDirectionalLockEnabled = !vertical
        delegate = self
        addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapped(_:))))
    }
    required init?(coder:NSCoder) { fatalError() }

    func apply(_ input:PageCanvas,settled:Bool = false) {
        guard !closed else { return }
        let jump = input.jump != model.jump
        let retry = input.revision != model.revision && input.revision > 0
        let old = model.signature, fresh = input.signature
        let resize = model.gap != input.gap || model.before != input.before || model.after != input.after || old != fresh
        // Appending at the physical end cannot move a visible pixel. Prepending,
        // OCR removals and RTL insertions must wait until UIKit releases the drag.
        let appendOnly = input.mode != 2 && model.gap == input.gap && model.before == input.before &&
            fresh.count > old.count && fresh.starts(with:old) && model.after == input.chapters[old.count].edition
        if resize && !jump && moving && !settled && !appendOnly {
            deferred = input
            return
        }
        let updateCards = model.hints != input.hints
        deferred = nil
        model = input
        if backgroundColor != input.background { backgroundColor = input.background }
        if resize { dirty = true }
        if jump { jumpTo = input.start; last = nil; animatingTap = false }
        if retry {
            requested.removeAll()
            for page in active.values where page.picture.image == nil && page.source?.isFileURL == false {
                page.fetch()
            }
        }
        if resize || jump || retry || updateCards {
            rendered = nil
            setNeedsLayout()
        }
    }

    private func missing(_ info:ChapterBreak) -> Edition? {
        if model.before?.id == info.old.id { return info.old }
        if model.after?.id == info.new.id { return info.new }
        return nil
    }
    private func seek(_ target:CGPoint) {
        guard let lane else { return }
        let point = lane.clamp(target)
        guard point != contentOffset else { return }
        animatingTap = !UIAccessibility.isReduceMotionEnabled
        setContentOffset(point,animated:animatingTap)
    }
    @objc private func backSwipe() {
        guard model.allowDown,let lane,!lane.cells.isEmpty else { return }
        let i = lane.index(bounds.midX)
        guard i > 0,case .page = lane.cells[i].content,
              case .boundary = lane.cells[i-1].content else { return }
        seek(lane.cells[i-1].frame.origin)
    }
    private func activate(_ info:ChapterBreak,back:Bool) {
        guard let lane,let i = lane.indices[.boundary(info.old.id,info.new.id)] else { return }
        let j = back ? i-1 : i+1
        guard lane.cells.indices.contains(j) else {
            if let target = missing(info) { model.request(target,true) }
            return
        }
        let frame = lane.cells[j].frame
        var point = frame.origin
        if vertical && back { point.y = max(point.y,frame.maxY-bounds.height) }
        seek(point)
    }
    @objc private func tapped(_ gesture:UITapGestureRecognizer) {
        let pt = gesture.location(in:self)
        guard let lane,!lane.cells.isEmpty,!(hitTest(pt,with:nil) is UIControl),bounds.width > 0 else { return }
        let edge = ReaderEdges.step(Double((pt.x-bounds.minX)/bounds.width))
        let cell = lane.cells[lane.index(vertical ? pt.y : pt.x)]
        if case let .boundary(info) = cell.content {
            let reverse = model.tapEdges && edge != 0 ? (model.mode == 2 ? edge > 0 : edge < 0) : model.start.item == info.new.id
            activate(info,back:reverse)
            return
        }
        guard model.tapEdges,edge != 0 else { model.tap(); return }
        if vertical {
            seek(CGPoint(x:0,y:bounds.minY+CGFloat(edge)*bounds.height*0.86))
        } else {
            seek(CGPoint(x:((bounds.minX/bounds.width).rounded()+CGFloat(edge))*bounds.width,y:0))
        }
    }
    func scrollViewWillBeginDragging(_ scrollView:UIScrollView) { animatingTap = false }
    func scrollViewDidEndDragging(_ scrollView:UIScrollView,willDecelerate decelerate:Bool) {
        if !decelerate { settle() }
    }
    func scrollViewDidEndDecelerating(_ scrollView:UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ scrollView:UIScrollView) { animatingTap = false; settle() }
    private func settle() {
        if let deferred { apply(deferred,settled:true) }
        setNeedsLayout()
    }
    func clear() {
        closed = true
        delegate = nil
        deferred = nil
        for v in active.values { v.work?.cancel(); v.removeFromSuperview() }
        active.removeAll()
        for v in cards.values { v.removeFromSuperview() }
        cards.removeAll()
    }

    private func buildLane() {
        let next = ReadingLane(model.chapters,before:model.before,after:model.after,filter:model.filter,
                               mode:model.mode,viewport:bounds.size,gap:model.gap)
        let point:CGPoint?
        if moving,jumpTo == nil,lane?.viewport == bounds.size,!visibleCellMoved(in:next) {
            // Leave momentum and any rubber banding entirely to UIScrollView.
            point = nil
        } else if let lane,jumpTo == nil {
            point = next.anchored(from:lane,offset:contentOffset,fallback:last ?? model.start)
        } else { point = next.position(jumpTo ?? model.start) }
        requested = requested.filter { $0 == model.before?.id || $0 == model.after?.id }
        lane = next
        rendered = nil
        dirty = false
        jumpTo = nil
        UIView.performWithoutAnimation {
            if contentSize != next.size { contentSize = next.size }
            if let point,contentOffset != point { contentOffset = point }
        }
    }
    private func visibleCellMoved(in next:ReadingLane) -> Bool {
        guard let lane,!lane.cells.isEmpty else { return true }
        let i = lane.index(vertical ? bounds.minY : bounds.midX)
        let cell = lane.cells[i]
        guard let j = next.indices[cell.content.key] else { return true }
        return next.cells[j].frame != cell.frame
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !closed,!layingOut,bounds.width > 0,bounds.height > 0 else { return }
        layingOut = true
        defer { layingOut = false }
        if dirty || bounds.size != lane?.viewport { buildLane() }
        guard let lane,!lane.cells.isEmpty else { return }
        if let point = jumpTo {
            jumpTo = nil
            setContentOffset(lane.position(point),animated:false)
        }
        let top = lane.index(vertical ? bounds.minY : bounds.midX)
        let lower = vertical ? top : lane.index(bounds.minX)
        let upper = lane.index(vertical ? bounds.maxY-0.5 : bounds.maxX-0.5)
        let i = lane.focus(top:top,upper:upper,viewport:bounds)
        let range = max(0,min(lower,upper)-2)...min(lane.cells.count-1,max(lower,upper)+2)
        // Do not allocate sets, walk the view hierarchy or rebuild frames on
        // every scroll tick. Reconcile only when the visible range changes.
        if rendered != range {
            rendered = range
            for key in Array(active.keys) where !range.contains(lane.indices[key] ?? -1) {
                active[key]?.work?.cancel()
                active.removeValue(forKey:key)?.removeFromSuperview()
            }
            for key in Array(cards.keys) where !range.contains(lane.indices[key] ?? -1) {
                cards.removeValue(forKey:key)?.removeFromSuperview()
            }
            render(lane.cells[i])
            for j in range where j != i { render(lane.cells[j]) }
        }
        for j in min(lower,upper)...max(lower,upper) {
            let item = lane.cells[j]
            if case let .boundary(info) = item.content {
                if let target = missing(info),item.frame.intersects(bounds),requested.insert(target.id).inserted {
                    DispatchQueue.main.async { [weak self] in
                        guard let self,!self.closed,self.missing(info)?.id == target.id else { return }
                        self.model.request(target,false)
                    }
                }
            } else if vertical,let view = active[item.content.key],view.picture.image == nil {
                view.position(bounds)
            }
        }
        if !vertical && (moving || abs(lane.cells[i].frame.midX-bounds.midX) > 1) { return }
        let cell = lane.cells[i]
        guard case let .page(e,p,final) = cell.content else { return }
        let ready = active[cell.content.key]?.picture.image != nil
        let fraction = vertical ? max(0,min(1,(bounds.minY-cell.frame.minY)/cell.frame.height)) : 0
        let spot = Spot(e.id,p.page,p.id,Double(fraction))
        let end = final && ready && (!vertical || bounds.maxY >= cell.frame.maxY-1)
        let reportEnd = end && lastEnd != e.id
        if !end { lastEnd = nil }
        if reportEnd { lastEnd = e.id }
        let changed = last?.item != spot.item || last?.leaf != spot.leaf || lastReady != ready ||
                      (!moving && abs((last?.fraction ?? 0)-spot.fraction) > 0.0001)
        guard changed || reportEnd else { return }
        last = spot
        lastReady = ready
        let ticket = model.jump
        DispatchQueue.main.async { [weak self] in
            guard let self,!self.closed,self.model.jump == ticket else { return }
            if changed { self.model.changed(spot,ready) }
            if reportEnd { self.model.reachedEnd(e) }
        }
    }

    private func render(_ cell:ReadingLane.Cell) {
        let key = cell.content.key
        switch cell.content {
        case let .boundary(info):
            let target = missing(info)
            let card:ChapterCard
            if let current = cards[key] { card = current }
            else {
                card = ChapterCard(frame:cell.frame)
                card.proceed = { [weak self] in self?.activate(info,back:self?.model.start.item == info.new.id) }
                cards[key] = card
                addSubview(card)
            }
            if card.frame != cell.frame { card.frame = cell.frame }
            card.configure(info,hint:target.flatMap{model.hints[$0.id]})
        case let .page(_,leaf,_):
            if let old = active[key],old.source == leaf.url {
                if old.frame != cell.frame { old.frame = cell.frame; old.position(bounds) }
                else if vertical && old.picture.image == nil { old.position(bounds) }
                return
            }
            active[key]?.work?.cancel()
            active[key]?.removeFromSuperview()
            let v = LeafView(frame:cell.frame)
            v.source = leaf.url
            v.resolution = min(2000,bounds.width*traitCollection.displayScale)
            v.onLoad = { [weak self] in self?.setNeedsLayout() }
            active[key] = v
            addSubview(v)
            v.position(bounds)
            v.fetch()
        }
    }
}
