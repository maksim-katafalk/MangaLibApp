import Foundation
import ImageIO
import CryptoKit

actor PageBytes {
    static let shared = PageBytes()
    private var credits = [URL:Bool]()
    private func cachedCredit(_ url:URL) -> Bool? { Privacy.isOn ? nil : credits[url] }
    private func storeCredit(_ result:Bool,_ url:URL,epoch:Int) {
        guard !Privacy.isOn,epoch == generation else { return }
        if credits.count >= 48 { credits.removeAll(keepingCapacity:true) }
        credits[url] = result
    }
    private let ram = NSCache<NSURL,NSData>()
    private struct Fetch:Hashable { let url:URL; let wifi:Bool; let revision:Int }
    private var pending:[Fetch:(id:UUID,task:Task<Data,Error>)] = [:]
    func interruptPending(before revision:Int) {
        for (key,entry) in pending where key.revision < revision {
            entry.task.cancel()
            pending.removeValue(forKey:key)
        }
    }
    private let folder = URL.cachesDirectory.appendingPathComponent("Reader",isDirectory:true)
    private let fs = FileManager.default
    private var bytesSinceTrim = 0
    private var generation = 0
    init() {
        ram.totalCostLimit = 72 * 1024 * 1024
        try? fs.createDirectory(at:folder,withIntermediateDirectories:true)
    }
    private func cacheFile(_ url:URL) -> URL {
        let hash = SHA256.hash(data:Data(url.absoluteString.utf8)).map{String(format:"%02x",$0)}.joined()
        return folder.appendingPathComponent(hash)
    }
    private func files() -> [(URL,Int,Date)] {
        let keys:Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey]
        let urls = (try? fs.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys))) ?? []
        return urls.compactMap { url in
            guard let props = try? url.resourceValues(forKeys:keys) else { return nil }
            return (url,props.fileSize ?? 0,props.contentModificationDate ?? .distantPast)
        }
    }
    func size() -> Int { files().reduce(0){$0 + $1.1} }
    func trim() {
        let found = files().sorted{$0.2 < $1.2}
        var bytes = found.reduce(0){$0 + $1.1}
        for item in found where bytes > 384*1024*1024 {
            try? fs.removeItem(at:item.0)
            bytes -= item.1
        }
        bytesSinceTrim = 0
    }
    func clear() {
        generation += 1
        Artwork.opening.removeAllObjects()
        ram.removeAllObjects()
        credits.removeAll()
        for file in files() { try? fs.removeItem(at:file.0) }
    }
    func releaseMemory() {
        Artwork.opening.removeAllObjects()
        generation += 1
        ram.removeAllObjects()
        credits.removeAll()
        Artwork.http.configuration.urlCache?.removeAllCachedResponses()
    }
    func get(_ url:URL,wifiOnly:Bool = false) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf:url,options:.mappedIfSafe) }
        if let data = ram.object(forKey:url as NSURL) { return data as Data }
        let key = Fetch(url:url,wifi:wifiOnly,revision:Routes.shared.epoch)
        if let task = pending[key]?.task { return try await task.value }
        let epoch = generation
        let retain = !Privacy.isOn && Leaf.location(url.absoluteString) != nil
        let path = cacheFile(url)
        if retain, let bytes = try? Data(contentsOf:path,options:.mappedIfSafe) {
            try? fs.setAttributes([.modificationDate:Date()],ofItemAtPath:path.path)
            return bytes
        }
        let task = Task<Data,Error> {
            var request = URLRequest(url:url)
            if wifiOnly { request.allowsCellularAccess = false }
            request.setValue("https://mangalib.org/",forHTTPHeaderField:"Referer")
            let (bytes,response) = try await Routes.shared.get(request) { try await Artwork.http.data(for:$0) }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = CGImageSourceCreateWithData(bytes as CFData,nil),
                  CGImageSourceGetCount(image) > 0 else { throw Problem("Нет изображения.") }
            return bytes
        }
        let token = UUID()
        pending[key] = (token,task)
        defer { if pending[key]?.id == token { pending[key] = nil } }
        let bytes = try await task.value
        if epoch == generation {
            ram.setObject(bytes as NSData,forKey:url as NSURL,cost:bytes.count)
            if retain && !Privacy.isOn {
                try? bytes.write(to:path,options:.atomic)
                bytesSinceTrim += bytes.count
                if bytesSinceTrim >= 16*1024*1024 { trim() }
            }
        }
        return bytes
    }
    nonisolated static func warm(_ pages:[Leaf],from page:Int) async {
        let pivot = PageRules.index(pages,at:page)
        let order = Array(pages.dropFirst(pivot)) + Array(pages.prefix(pivot).reversed())
        await withTaskGroup(of:Void.self) { group in
            for lane in 0..<3 {
                group.addTask {
                    for i in stride(from:lane,to:order.count,by:3) {
                        guard !Task.isCancelled else { return }
                        _ = try? await PageBytes.shared.get(order[i].url)
                    }
                }
            }
        }
    }
    nonisolated static func credit(_ leaf:Leaf,wifiOnly:Bool = false) async -> Bool {
        if let result = await shared.cachedCredit(leaf.url) { return result }
        let epoch = await shared.generation
        let retain = !Privacy.isOn
        guard !Task.isCancelled, let data = try? await shared.get(leaf.url,wifiOnly:wifiOnly), !Task.isCancelled else { return false }
        let result = CreditOCR.check(data)
        if retain && !Task.isCancelled { await shared.storeCredit(result,leaf.url,epoch:epoch) }
        return result
    }
}

// The view owns one speculative request. Taking it transfers ownership to open().
@MainActor final class NextChapter:ObservableObject {
    private var id:Int?
    private var task:Task<[Leaf],Error>?
    func cancel() {
        task?.cancel()
        task = nil
        id = nil
    }
    func take(_ choice:Edition) -> Task<[Leaf],Error>? {
        guard id == choice.id, !Privacy.isOn else { cancel(); return nil }
        defer { task = nil; id = nil }
        return task
    }
    func prepare(_ api:Service,_ book:Book,_ choice:Edition,_ owner:Int) async {
        guard !Task.isCancelled, !Privacy.isOn, owner == api.owner else { return }
        cancel()
        id = choice.id
        let wifi = DownloadPolicy.wifiOnly
        let request = Task(priority:.utility) { try await api.pages(book,choice,wifiOnly:wifi) }
        task = request
        guard let pages = try? await request.value, !Task.isCancelled else { return }
        // Prepare the opening spread first. Keep bulk transfers on a single lane.
        if let first = pages.first, id == choice.id, !Privacy.isOn,owner == api.owner,
           !wifi || Shelf.shared.wireless {
            if pages.count > 1, UserDefaults.standard.bool(forKey:"hideCredits") {
                async let scan = PageBytes.credit(first,wifiOnly:wifi)
                _ = try? await PageBytes.shared.get(pages[1].url,wifiOnly:wifi)
                _ = await scan
            } else {
                _ = try? await PageBytes.shared.get(first.url,wifiOnly:wifi)
            }
        }
        // Decode the first visible frame before the reader reaches the divider.
        for leaf in pages.prefix(3) {
            guard !Task.isCancelled,id == choice.id,owner == api.owner,!Privacy.isOn,
                  !wifi || Shelf.shared.wireless else { return }
            if pages.count > 1, UserDefaults.standard.bool(forKey:"hideCredits"),
               await PageBytes.credit(leaf,wifiOnly:wifi) { continue }
            if let image = try? await Artwork.image(leaf.url,width:2000,wifiOnly:wifi),
               !Task.isCancelled,id == choice.id,owner == api.owner,!Privacy.isOn {
                Artwork.opening.setObject(image,forKey:leaf.url as NSURL,cost:Int(image.size.width*image.size.height*4))
            }
            break
        }
        for leaf in pages.dropFirst() {
            guard !Task.isCancelled, id == choice.id, owner == api.owner, !Privacy.isOn,
                  !wifi || Shelf.shared.wireless else { break }
            _ = try? await PageBytes.shared.get(leaf.url,wifiOnly:wifi)
        }
    }
}
