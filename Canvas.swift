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

struct ChapterBreak:Equatable {
    let old:Edition
    let new:Edition
    var backward:Bool { old.order > new.order }
}

// Same view and layout while scrolling and while the next strip prepares its first frame.
final class ChapterCard:UIView {
    private let title = UILabel()
    var proceed:(()->Void)?
    var info:ChapterBreak? {
        didSet {
            guard info != oldValue,let info else { return }
            let body = NSMutableAttributedString(string:"")
            func part(_ text:String,_ heading:Bool) {
                body.append(NSAttributedString(string:text,attributes:[
                    .font:UIFont.preferredFont(forTextStyle:heading ? .headline : .body),
                    .foregroundColor:heading ? UIColor.white : UIColor(white:0.72,alpha:1)
                ]))
            }
            part(info.backward ? "Текущая глава\n" : "Прочитано\n",true)
            part(info.old.lineTitle+"\n\n",false)
            part(info.backward ? "Предыдущая глава\n" : "Следующая глава\n",true)
            part(info.new.lineTitle,false)
            if info.new.translatorID != info.old.translatorID { part("\n"+info.new.displayTeam,false) }
            title.attributedText = body
            accessibilityLabel = body.string
            setNeedsLayout()
        }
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
struct BreakScreen:UIViewRepresentable {
    let pause:ChapterBreak
    func makeUIView(context:Context) -> ChapterCard { ChapterCard(frame:.zero) }
    func updateUIView(_ ui:ChapterCard,context:Context) { ui.info = pause }
}

struct PageCanvas:UIViewRepresentable {
    let leaves:[Leaf]
    let mode:Int
    let start:Spot
    let jump:Int
    let background:UIColor
    let gap:CGFloat
    let divider:ChapterBreak?
    let tapEdges:Bool
    let allowDown:Bool
    let revision:Int
    let changed:(Spot,Bool)->Void
    let reachedEnd:()->Void
    let tap:()->Void
    let next:()->Void
    let previous:()->Void
    func makeUIView(context:Context) -> PageStrip { PageStrip(self) }
    func updateUIView(_ ui:PageStrip,context:Context) {
        let moved = ui.model.jump != jump
        let retry = ui.model.revision != revision && revision > 0
        let resized = ui.model.gap != gap || ui.model.divider != divider || ui.model.leaves.map(\.id) != leaves.map(\.id)
        if resized && !moved && ui.inMotion {
            ui.deferred = self
            return
        }
        ui.deferred = nil
        ui.model = self
        ui.backgroundColor = background
        if resized { ui.rebuild() }
        else if retry { ui.retryMissing() }
        if moved { ui.move(start) }
    }
    static func dismantleUIView(_ ui:PageStrip,coordinator:()) { ui.clear() }
}

final class PageStrip:UIScrollView,UIScrollViewDelegate {
    var model:PageCanvas
    private let card = ChapterCard(frame:.zero)
    private var beganOnCard = false
    private var restoreCard = false
    var deferred:PageCanvas?
    var inMotion:Bool { isDragging || isDecelerating }
    private var onCard:Bool {
        guard model.divider != nil,!card.isHidden else { return false }
        return model.mode == 0 ? bounds.minY >= card.frame.minY-1 : abs(bounds.midX-card.frame.midX) < 1
    }
    private var boxes:[CGRect] = []
    private var active:[Int:LeafView] = [:]
    private var size = CGSize.zero
    private var last:Spot
    private var lastReady:Bool?
    private var beganAtStart = false
    private var sentEnd = false
    private var layingOut = false
    init(_ input:PageCanvas) {
        model = input
        last = input.start
        super.init(frame:.zero)
        backgroundColor = input.background
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        isPagingEnabled = model.mode != 0
        alwaysBounceVertical = model.mode == 0
        semanticContentAttribute = .forceLeftToRight
        if model.mode != 0 {
            decelerationRate = .fast
            let down = UISwipeGestureRecognizer(target:self,action:#selector(backSwipe))
            down.direction = .down
            addGestureRecognizer(down)
        }
        card.isHidden = true
        card.proceed = { [weak self] in self?.model.next() }
        addSubview(card)
        isDirectionalLockEnabled = model.mode != 0
        alwaysBounceHorizontal = model.mode != 0
        delegate = self
        let gesture = UITapGestureRecognizer(target:self,action:#selector(tapped(_:)))
        addGestureRecognizer(gesture)
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc private func backSwipe() {
        if model.allowDown,let first = boxes.first, abs(bounds.minX-first.minX) <= 1, active[0]?.picture.image != nil {
            model.previous()
        }
    }
    func retryMissing() {
        for page in active.values where page.picture.image == nil && page.source?.isFileURL == false { page.fetch() }
    }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in:self)
        guard !(hitTest(pt,with:nil) is UIControl),bounds.width > 0 else { return }
        if onCard {
            let x = pt.x-bounds.minX
            if model.tapEdges && (model.mode == 2 ? x > bounds.width*0.75 : x < bounds.width*0.25) {
                setContentOffset(endOfPages,animated:true)
            } else { model.next() }
            return
        }
        let edge = ReaderEdges.step(Double((pt.x-bounds.minX)/bounds.width))
        guard model.tapEdges,edge != 0 else { model.tap(); return }
        if model.mode == 0 {
            let y = bounds.minY + CGFloat(edge)*bounds.height*0.86
            setContentOffset(CGPoint(x:0,y:max(0,min(y,contentSize.height-bounds.height))),animated:true)
        } else {
            // Physical left/right coordinates already follow the RTL layout.
            let x = ((bounds.minX/bounds.width).rounded()+CGFloat(edge))*bounds.width
            setContentOffset(CGPoint(x:max(0,min(x,contentSize.width-bounds.width)),y:0),animated:true)
        }
    }
    func scrollViewWillBeginDragging(_ scrollView:UIScrollView) {
        beganOnCard = onCard
        guard let first = boxes.first else { beganAtStart = false; return }
        beganAtStart = abs(bounds.minX-first.minX) <= 1 && bounds.minY <= 1 && active[0]?.picture.image != nil
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        defer { beganAtStart = false }
        let drag = panGestureRecognizer.translation(in:self)
        if PageRules.back(mode:model.mode,atStart:beganAtStart,dx:Double(drag.x),dy:Double(drag.y)) {
            model.previous()
            return
        }
        if beganOnCard,PageRules.turn(mode:model.mode,dx:Double(drag.x),dy:Double(drag.y)) {
            model.next()
            return
        }
        if !decelerate { settle() }
    }
    private var endOfPages:CGPoint {
        guard let last = boxes.last else { return .zero }
        return CGPoint(x:last.minX,y:max(0,last.maxY-bounds.height))
    }
    func scrollViewWillEndDragging(_ scrollView:UIScrollView,withVelocity velocity:CGPoint,targetContentOffset:UnsafeMutablePointer<CGPoint>) {
        guard model.mode == 0,!card.isHidden else { return }
        if beganOnCard {
            if velocity.y >= 0 && bounds.minY >= card.frame.minY-1 {
                targetContentOffset.pointee.y = card.frame.minY
            }
            return
        }
        let end = endOfPages.y
        if bounds.minY < end-1 {
            targetContentOffset.pointee.y = min(end,targetContentOffset.pointee.y)
        } else if targetContentOffset.pointee.y > end && (velocity.y > 0.12 || bounds.minY > end+36) {
            targetContentOffset.pointee.y = card.frame.minY
        }
    }
    func scrollViewDidEndDecelerating(_ scrollView:UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ scrollView:UIScrollView) { settle() }
    private func settle() {
        setNeedsLayout()
        if let deferred {
            let keepCard = onCard
            self.deferred = nil
            model = deferred
            rebuild()
            layoutIfNeeded()
            if keepCard && !card.isHidden { setContentOffset(card.frame.origin,animated:false) }
        }
    }
    func rebuild() {
        restoreCard = onCard
        size = .zero
        boxes = []
        lastReady = nil
        setNeedsLayout()
    }
    func clear() {
        for v in active.values { v.work?.cancel(); v.removeFromSuperview() }
        active.removeAll()
    }
    func move(_ spot:Spot) {
        last = spot
        lastReady = nil
        guard !boxes.isEmpty else { return }
        let i = model.leaves.firstIndex(where:{$0.id == spot.leaf}) ?? PageRules.index(model.leaves,at:spot.page)
        let rect = boxes[i]
        let y = rect.minY + rect.height*CGFloat(model.leaves[i].page == spot.page ? spot.fraction : 0)
        setContentOffset(CGPoint(x:rect.minX,y:max(0,min(endOfPages.y,y))),animated:false)
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !layingOut, bounds.width > 0, bounds.height > 0 else { return }
        layingOut = true
        defer { layingOut = false }
        let vertical = model.mode == 0
        if bounds.size != size {
            // Preserve decoded, visible images across changes to the OCR filter.
            let previous = active
            active.removeAll(keepingCapacity:true)
            size = bounds.size
            let hasCard = model.divider != nil
            card.info = model.divider
            card.isHidden = !hasCard
            var y:CGFloat = 0
            boxes = model.leaves.enumerated().map { index,leaf in
                let h = vertical ? (size.width*CGFloat(leaf.ratio)).rounded(.up) : size.height
                let slot = PageRules.slot(index,count:model.leaves.count,mode:model.mode,divider:hasCard)
                let x = vertical ? 0 : CGFloat(slot)*size.width
                let frame = CGRect(x:x,y:y,width:size.width,height:h)
                if vertical { y += h + (index+1 < model.leaves.count ? model.gap : 0) }
                return frame
            }
            let count = boxes.count+(hasCard ? 1 : 0)
            let slot = PageRules.slot(boxes.count,count:boxes.count,mode:model.mode,divider:hasCard)
            card.frame = CGRect(x:vertical ? 0 : CGFloat(slot)*size.width,y:vertical ? max(y,size.height) : 0,width:size.width,height:size.height)
            contentSize = CGSize(width:vertical ? size.width : size.width*CGFloat(count),
                                 height:vertical ? max(y,size.height)+(hasCard ? size.height : 0) : size.height)
            for view in previous.values {
                if let index = model.leaves.firstIndex(where:{$0.url == view.source}),active[index] == nil {
                    view.frame = boxes[index]
                    view.position(bounds)
                    active[index] = view
                } else {
                    view.work?.cancel()
                    view.removeFromSuperview()
                }
            }
            if restoreCard && hasCard { setContentOffset(card.frame.origin,animated:false) }
            else { move(last) }
            restoreCard = false
        }
        let point = CGPoint(x:bounds.midX,y:vertical ? max(0,bounds.minY)+1 : bounds.midY)
        guard !boxes.isEmpty else { return }
        let i:Int
        if vertical {
            var low = 0,high = boxes.count
            while low < high {
                let mid = (low+high)/2
                if boxes[mid].maxY <= point.y { low = mid+1 } else { high = mid }
            }
            i = min(low,boxes.count-1)
        } else {
            let physical = max(0,Int(floor(point.x/size.width)))
            let logical = PageRules.slot(physical,count:boxes.count,mode:model.mode,divider:model.divider != nil)
            i = min(boxes.count-1,max(0,logical))
        }
        var visible = [i]
        if vertical {
            var j = i+1
            while j < boxes.count && boxes[j].minY < bounds.maxY { visible.append(j); j += 1 }
        } else {
            if i > 0 { visible.append(i-1) }
            if i+1 < boxes.count { visible.append(i+1) }
        }
        let ahead = visible.last ?? i
        let keep = Set(visible + [i-2,i-1,ahead+1,ahead+2]).filter{boxes.indices.contains($0)}
        for id in Array(active.keys) where !keep.contains(id) {
            active[id]?.work?.cancel()
            active.removeValue(forKey:id)?.removeFromSuperview()
        }
        for id in [i] + keep.filter({$0 != i}) {
            if active[id] == nil {
                let v = LeafView(frame:boxes[id])
                v.source = model.leaves[id].url
                v.resolution = min(2000,size.width*traitCollection.displayScale)
                v.onLoad = { [weak self] in self?.setNeedsLayout() }
                active[id] = v
                addSubview(v)
                v.fetch()
            }
            if active[id]?.picture.frame == .zero || (vertical && active[id]?.picture.image == nil) { active[id]?.position(bounds) }
        }
        // A partial horizontal swipe can reverse direction. Only commit settled pages.
        if !vertical && (inMotion || (!onCard && abs(bounds.midX-boxes[i].midX) > 1)) { return }
        if vertical && inMotion && lastReady != nil && last.page == model.leaves[i].page && lastReady == (active[i]?.picture.image != nil) { return }
        let progress = vertical ? max(0,min(1,(bounds.minY-boxes[i].minY)/boxes[i].height)) : 0
        let ready = active[i]?.picture.image != nil
        if !sentEnd, let final = boxes.last, active[boxes.count-1]?.picture.image != nil,
           vertical ? bounds.maxY >= final.maxY-1 : (onCard || abs(bounds.midX-final.midX) < 1) {
            sentEnd = true
            let action = model.reachedEnd
            DispatchQueue.main.async { action() }
        }
        let spot = Spot(model.start.item,model.leaves[i].page,model.leaves[i].id,Double(progress))
        if lastReady != ready || spot.page != last.page || (vertical && abs(spot.fraction-last.fraction) > 0.002) {
            last = spot
            lastReady = ready
            DispatchQueue.main.async { [weak self] in self?.model.changed(spot,ready) }
        }
    }
}
