import Foundation
import ImageIO
import Vision
import CryptoKit

actor PageBytes {
    static let shared = PageBytes()
    private let ram = NSCache<NSURL,NSData>()
    private var pending:[URL:Task<Data,Error>] = [:]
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
        ram.removeAllObjects()
        for file in files() { try? fs.removeItem(at:file.0) }
    }
    func releaseMemory() {
        generation += 1
        ram.removeAllObjects()
        Artwork.http.configuration.urlCache?.removeAllCachedResponses()
    }
    func get(_ url:URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf:url,options:.mappedIfSafe) }
        if let data = ram.object(forKey:url as NSURL) { return data as Data }
        if let task = pending[url] { return try await task.value }
        let epoch = generation
        let retain = !Privacy.isOn && Leaf.location(url.absoluteString) != nil
        let path = cacheFile(url)
        if retain, let bytes = try? Data(contentsOf:path,options:.mappedIfSafe) {
            try? fs.setAttributes([.modificationDate:Date()],ofItemAtPath:path.path)
            return bytes
        }
        let task = Task<Data,Error> {
            var request = URLRequest(url:url)
            request.setValue("https://mangalib.org/",forHTTPHeaderField:"Referer")
            let (bytes,response) = try await Artwork.http.data(for:request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = CGImageSourceCreateWithData(bytes as CFData,nil),
                  CGImageSourceGetCount(image) > 0 else { throw Problem("Нет изображения.") }
            return bytes
        }
        pending[url] = task
        defer { pending[url] = nil }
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
    nonisolated static func credits(in pages:[Leaf]) async -> Set<Int> {
        var result = Set<Int>()
        guard pages.count >= 4 else { return result }
        for i in pages.indices where i < 2 || i >= pages.count - 3 {
            guard !Task.isCancelled else { return [] }
            let p = pages[i]
            guard p.ratio < 3.8, let data = try? await shared.get(p.url), !Task.isCancelled else { continue }
            let matched:Bool = autoreleasepool {
                guard let source = CGImageSourceCreateWithData(data as CFData,nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source,0,
                          [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1550] as CFDictionary) else { return false }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["ru-RU","en-US"]
                request.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(cgImage:image,options:[:])
                do { try handler.perform([request]) } catch { return false }
                let words = (request.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:" ")
                return PageRules.suspicious(words)
            }
            if matched { result.insert(p.page) }
        }
        return result.count == pages.count ? [] : result
    }
}
