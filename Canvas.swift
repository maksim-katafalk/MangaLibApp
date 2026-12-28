import SwiftUI
import ImageIO

enum Artwork {
    static let http:URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = 4
        c.timeoutIntervalForRequest = 24
        c.urlCache = nil
        c.httpCookieStorage = nil
        return URLSession(configuration:c)
    }()
    static func image(_ url:URL, width:CGFloat,coverOnline:Bool? = nil) async throws -> UIImage {
        let bytes:Data
        if let coverOnline { bytes = try await CoverCache.shared.get(url,online:coverOnline) }
        else { bytes = try await PageBytes.shared.get(url) }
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
        spinner.startAnimating()
        work?.cancel()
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
        picture.frame = bounds
        let box = frame.intersection(visible)
        let y = box.isNull ? bounds.midY : box.midY-frame.minY
        spinner.center = CGPoint(x:bounds.midX,y:y)
        retry.frame = CGRect(x:0,y:y-24,width:bounds.width,height:48)
    }
}

// Hold only the viewport, never a bitmap of the entire chapter.
@MainActor final class PageBridge {
    weak var strip:PageStrip?
    func snapshot() -> UIImage? {
        guard let strip,strip.window != nil,!strip.bounds.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let box = CGRect(origin:.zero,size:strip.bounds.size)
        return UIGraphicsImageRenderer(size:box.size,format:format).image { _ in
            strip.drawHierarchy(in:box,afterScreenUpdates:false)
        }
    }
}

struct PageCanvas:UIViewRepresentable {
    let leaves:[Leaf]
    let mode:Int
    let start:Spot
    let jump:Int
    let background:UIColor
    let gap:CGFloat
    let tapEdges:Bool
    let revision:Int
    let changed:(Spot,Bool)->Void
    let reachedEnd:()->Void
    let tap:()->Void
    let next:()->Void
    let previous:()->Void
    let bridge:PageBridge
    func makeUIView(context:Context) -> PageStrip {
        let view = PageStrip(self)
        bridge.strip = view
        return view
    }
    func updateUIView(_ ui:PageStrip,context:Context) {
        let moved = ui.model.jump != jump
        let retry = ui.model.revision != revision && revision > 0
        let resized = ui.model.gap != gap || ui.model.leaves.map(\.id) != leaves.map(\.id)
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
        alwaysBounceVertical = true
        isDirectionalLockEnabled = model.mode != 0
        alwaysBounceHorizontal = model.mode != 0
        delegate = self
        let gesture = UITapGestureRecognizer(target:self,action:#selector(tapped(_:)))
        addGestureRecognizer(gesture)
    }
    required init?(coder:NSCoder) { fatalError() }
    func retryMissing() {
        for page in active.values where page.picture.image == nil && page.source?.isFileURL == false { page.fetch() }
    }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in:self)
        guard !(hitTest(pt,with:nil) is UIControl),bounds.width > 0 else { return }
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
        guard let first = boxes.first else { beganAtStart = false; return }
        beganAtStart = abs(bounds.minX-first.minX) <= 1 && bounds.minY <= 1 && active[0]?.picture.image != nil
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        defer { beganAtStart = false }
        let drag = panGestureRecognizer.translation(in:self)
        if lastReady == true,PageRules.previous(atStart:beganAtStart,dx:Double(drag.x),dy:Double(drag.y)) {
            model.previous()
            return
        }
        guard lastReady == true, let end = model.leaves.last,
              active[model.leaves.count-1]?.picture.image != nil,
              PageRules.next(mode:model.mode,x:contentOffset.x,y:contentOffset.y,
                  endX:contentSize.width-bounds.width,endY:contentSize.height-bounds.height) else { return }
        if last.page != end.page { model.changed(Spot(last.item,end.page,end.id),true) }
        model.reachedEnd()
        model.next()
    }
    func rebuild() {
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
        setContentOffset(CGPoint(x:rect.minX,y:max(0,min(contentSize.height-bounds.height,y))),animated:false)
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !layingOut, bounds.width > 0, bounds.height > 0 else { return }
        layingOut = true
        defer { layingOut = false }
        let vertical = model.mode == 0
        if bounds.size != size {
            clear()
            size = bounds.size
            var y:CGFloat = 0
            boxes = model.leaves.enumerated().map { index,leaf in
                let h = vertical ? (size.width*CGFloat(leaf.ratio)).rounded(.up) : size.height
                let slot = model.mode == 2 ? model.leaves.count-1-index : index
                let x = vertical ? 0 : CGFloat(slot)*size.width
                let frame = CGRect(x:x,y:y,width:size.width,height:h)
                if vertical { y += h + (index+1 < model.leaves.count ? model.gap : 0) }
                return frame
            }
            contentSize = CGSize(width:vertical ? size.width : size.width*CGFloat(boxes.count),height:vertical ? max(y,size.height) : size.height)
            move(last)
        }
        let point = CGPoint(x:bounds.midX,y:vertical ? max(0,bounds.minY)+1 : bounds.midY)
        guard let i = boxes.firstIndex(where:{vertical ? $0.maxY > point.y : $0.contains(point)}) else { return }
        let visible = boxes.indices.filter{boxes[$0].intersects(bounds)}
        let ahead = visible.last ?? i
        let keep = Set(visible + [i,i-1,ahead+1,ahead+2]).filter{boxes.indices.contains($0)}
        for id in Array(active.keys) where !keep.contains(id) {
            active[id]?.work?.cancel()
            active.removeValue(forKey:id)?.removeFromSuperview()
        }
        for id in [i] + keep.sorted() {
            if active[id] == nil {
                let v = LeafView(frame:boxes[id])
                v.source = model.leaves[id].url
                v.resolution = min(2000,size.width*traitCollection.displayScale)
                v.onLoad = { [weak self] in self?.setNeedsLayout() }
                active[id] = v
                addSubview(v)
                v.fetch()
            }
            active[id]?.position(bounds)
        }
        let progress = vertical ? max(0,min(1,(bounds.minY-boxes[i].minY)/boxes[i].height)) : 0
        let ready = active[i]?.picture.image != nil
        if !sentEnd, let final = boxes.last, active[boxes.count-1]?.picture.image != nil,
           vertical ? bounds.maxY >= final.maxY-1 : abs(bounds.midX-final.midX) < 1 {
            sentEnd = true
            let action = model.reachedEnd
            DispatchQueue.main.async { action() }
        }
        let spot = Spot(model.start.item,model.leaves[i].page,model.leaves[i].id,Double(progress))
        if lastReady != ready || spot.page != last.page || spot.fraction != last.fraction {
            last = spot
            lastReady = ready
            DispatchQueue.main.async { [weak self] in self?.model.changed(spot,ready) }
        }
    }
}
