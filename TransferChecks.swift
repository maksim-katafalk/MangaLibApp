#if TRANSFER_TESTS
import Foundation

// macOS test adapters. All sessions use a local URLProtocol, including retries.
@MainActor final class UIApplication {
    enum State { case active,background }
    static let shared = UIApplication()
    var applicationState:State = .active
}
@MainActor enum LifeCycle { static var finish:[String:()->Void] = [:] }
@MainActor final class EventLog {
    enum Area { case download }
    static let shared = EventLog()
    func write(_ area:Area,_ message:StaticString,failed:Bool = false,code:Int? = nil,error:Error? = nil) {
        print(message,code ?? 0)
    }
}
@MainActor final class DownloadQueue {
    static let shared = DownloadQueue()
    func wake() { Shelf.shared.schedule() }
    func refreshProgress() {}
    func discard(_ items:[SavedChapter],owner:Int,all:Bool) {}
}
actor CoverCache {
    static let shared = CoverCache()
    func warm(_ urls:[URL],maxRequests:Int,wifi:Bool) {}
}
final class PageFixture:URLProtocol,@unchecked Sendable {
    static let image = try! Data(contentsOf:URL(fileURLWithPath:"Icon.png"))
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let name = url.lastPathComponent
        if name == "full.png" {
            let full = NSError(domain:NSPOSIXErrorDomain,code:Int(ENOSPC))
            let e = NSError(domain:NSURLErrorDomain,code:-3000,userInfo:[NSUnderlyingErrorKey:full])
            client?.urlProtocol(self,didFailWithError:e)
            return
        }
        if request.value(forHTTPHeaderField:"X-Fixture") == "system" || name == "reject.png" {
            client?.urlProtocol(self,didFailWithError:URLError(.cannotCreateFile))
            return
        }
        let bytes = name == "bad.png" ? Data("<html>error</html>".utf8) : Self.image
        let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",
            headerFields:["Content-Type":"image/png","Content-Length":String(bytes.count)])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(bytes.prefix(17)))
        client?.urlProtocol(self,didLoad:Data(bytes.dropFirst(17)))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main enum TransferChecks {
    @MainActor static func wait(_ message:String,_ predicate:() -> Bool) async throws {
        for _ in 0..<1200 {
            if predicate() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        fatalError(message)
    }
    @MainActor static func main() async throws {
        precondition(URLError.cannotCreateFile.rawValue == -3000)
        precondition(!PageStream.outOfSpace(URLError(.cannotCreateFile)))
        precondition(PageStream.outOfSpace(NSError(domain:NSCocoaErrorDomain,code:NSFileWriteOutOfSpaceError)))
        let defaults = UserDefaults.standard
        defaults.set(true,forKey:"downloads.foreground")
        for key in ["downloads.serial","downloads.wifi","downloads.compress","privateReading"] {
            defaults.set(false,forKey:key)
        }
        Transfer.shared.backgrounds = []
        let shelf = Shelf.shared
        try await wait("Shelf restoration") { shelf.restored }
        let book = Book(["media":["slug_url":"1-test","name":"Fixture"]])!
        func add(_ id:Int,_ names:[String]) throws {
            let edition = Edition(id:id,order:id,volume:"1",num:String(id),branch:nil,team:"test")
            let pages = names.enumerated().map { j,name in
                Leaf(["chapter_id":id,"slug":j+1,"id":j+1,"width":100,"height":120,
                      "url":"/manga/test/\(id)/\(name)"],index:j,item:id)!
            }
            try shelf.add(7,book,edition,pages,mark:nil)
        }
        for (i,count) in [44,39,44].enumerated() {
            try add(i+1,(0..<count).map { "\($0).png" })
        }
        UIApplication.shared.applicationState = .background
        try await wait("Missing fallback") { shelf.items.count == 3 && shelf.items.allSatisfy{$0.direct == true} }
        precondition(shelf.items.allSatisfy{$0.done.isEmpty && $0.failures.isEmpty})
        UIApplication.shared.applicationState = .active
        shelf.schedule()
        try await wait("Missing pages") { shelf.items.allSatisfy{$0.complete} }
        let fs = FileManager.default
        var verified = 0
        for item in shelf.items {
            precondition(item.failures.isEmpty && item.noSpace != true)
            for leaf in item.local {
                let actual = try Data(contentsOf:leaf.url)
                precondition(actual == PageFixture.image)
                verified += 1
            }
            let files = try fs.contentsOfDirectory(atPath:item.folder.path)
            precondition(files.count == item.leaves.count)
        }
        precondition(verified == 127)
        print("DOWNLOAD -3000: 127/127 local images byte verified across 44 + 39 + 44, background pause and resume passed")
        defaults.set(true,forKey:"downloads.serial")
        try add(4,["0.png","bad.png","reject.png","3.png"])
        try await wait("Unbounded retry or lost page") { shelf.items[0].done.count + shelf.items[0].failures.count == 4 }
        let mixed = shelf.items[0]
        precondition(mixed.done == [0,3] && mixed.failures == [1,2])
        let files = try fs.contentsOfDirectory(atPath:mixed.folder.path)
        precondition(Set(files) == ["0","3"])
        let interrupted = PageStream(destination:SavedChapter.file(mixed.id,1))
        interrupted.append(Data([0,1,2]))
        interrupted.close()
        precondition(fs.fileExists(atPath:interrupted.path.path))
        PageStream.removeInterrupted(in:mixed.folder)
        precondition(!fs.fileExists(atPath:interrupted.path.path))
        precondition(fs.fileExists(atPath:SavedChapter.file(mixed.id,0).path))
        try add(5,["full.png","unused.png"])
        try await wait("ENOSPC not surfaced") { shelf.items[0].noSpace == true }
        precondition(shelf.items[0].failures.count == 2 && shelf.items[0].direct != true)
        print("DOWNLOAD serial queue, invalid images, repeated error, interrupted file cleanup and ENOSPC passed")
    }
}
#endif
