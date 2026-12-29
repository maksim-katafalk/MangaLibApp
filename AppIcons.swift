import Foundation

private let palettes:[(name:String,label:String,rgb:UInt32,background:UInt32)] = [
    ("Icon","MangaLib",0,0), ("Noir","Белая на чёрном",0xffffff,0),
    ("Paper","Чёрная на белом",0,0xffffff), ("Ember","Оранжевая на чёрном",0xff9000,0),
    ("Sun","Чёрная на оранжевом",0x000000,0xff9200), ("Classic","Классическая",0,0)
]

private enum IconSelection {
    // The logical picker key can differ from the bundle key or a loose icon filename.
    static func resolve(saved:String?,reported:String?) -> String {
        if let saved,palettes.contains(where:{$0.name == saved}) { return saved }
        var name = ((reported ?? "") as NSString).lastPathComponent
        for suffix in [".png","~ipad","~iphone","@3x","@2x","60x60","83.5","76","60"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        if name == "MonoDark" { return "Noir" }
        return palettes.first(where:{$0.name == name})?.name ?? "Icon"
    }
}

#if ICON_BUILD
import CoreGraphics
import ImageIO

@main enum GenerateAppIcons {
    static func main() throws {
        for option in palettes {
            precondition(IconSelection.resolve(saved:option.name,reported:nil) == option.name)
            precondition(IconSelection.resolve(saved:option.name,reported:"Paper") == option.name)
        }
        precondition(IconSelection.resolve(saved:nil,reported:"MonoDark60@3x.png") == "Noir")
        precondition(IconSelection.resolve(saved:nil,reported:"Ember60x60") == "Ember")
        precondition(IconSelection.resolve(saved:"missing",reported:"Sun76@2x~ipad.png") == "Sun")
        precondition(IconSelection.resolve(saved:nil,reported:nil) == "Icon")
        print("Icon selection and stale system state checks passed")
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        func image(_ file:String) -> CGImage {
            let input = CGImageSourceCreateWithURL(URL(fileURLWithPath:file) as CFURL,nil)!
            return CGImageSourceCreateImageAtIndex(input,0,nil)!
        }
        let site = image("SiteIcon.png")
        let old = image("Icon.png")
        let color = CGColorSpace(name:CGColorSpace.sRGB)!
        let format = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        func context(_ n:Int) -> CGContext {
            CGContext(data:nil,width:n,height:n,bitsPerComponent:8,bytesPerRow:4*n,space:color,bitmapInfo:format)!
        }
        // Both the white letter and orange brackets have a full red channel.
        for palette in palettes {
            var source = palette.name == "Classic" ? old : site
            if !["Icon","Classic"].contains(palette.name) {
                let w = site.width
                let ctx = context(w)
                ctx.draw(site,in:CGRect(x:0,y:0,width:w,height:w))
                let ptr = ctx.data!.assumingMemoryBound(to:UInt8.self)
                let bg = Int(ptr[0])
                precondition(bg < 200)
                for i in 0..<(w*w) {
                    let alpha = max(0,Int(ptr[i*4])-bg)
                    for ch in 0..<3 {
                        let shift = (2-ch)*8
                        let a = Int((palette.rgb >> shift) & 255)
                        let b = Int((palette.background >> shift) & 255)
                        ptr[i*4+ch] = UInt8((b*(255-bg-alpha)+a*alpha)/(255-bg))
                    }
                }
                source = ctx.makeImage()!
            }
            for (file,size) in [("60",60),("60@2x",120),("60@3x",180),("76",76),("76@2x",152),("83.5@2x",167)] {
                let ctx = context(size)
                ctx.interpolationQuality = .high
                ctx.draw(source,in:CGRect(x:0,y:0,width:size,height:size))
                let basename = palette.name == "Noir" ? "MonoDark" : palette.name
                let url = root.appendingPathComponent(basename+file+".png")
                let out = CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!
                CGImageDestinationAddImage(out,ctx.makeImage()!,nil)
                precondition(CGImageDestinationFinalize(out))
                if size == 180 {
                    try Data(contentsOf:url).write(to:root.appendingPathComponent("Preview-"+palette.name+".png"))
                }
            }
        }
        let file = root.appendingPathComponent("Info.plist")
        var plist = try PropertyListSerialization.propertyList(from:Data(contentsOf:file),format:nil) as! [String:Any]
        for ipad in [true,false] {
            var variants = [String:Any]()
            let sizes = ipad ? ["60","76","83.5"] : ["60"]
            for item in palettes.dropFirst() {
                let basename = item.name == "Noir" ? "MonoDark" : item.name
                variants[basename] = ["CFBundleIconFiles":sizes.map{basename+$0}]
            }
            plist[ipad ? "CFBundleIcons~ipad" : "CFBundleIcons"] = [
                "CFBundlePrimaryIcon":["CFBundleIconFiles":sizes.map{"Icon"+$0}],
                "CFBundleAlternateIcons":variants
            ] as [String:Any]
        }
        try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0).write(to:file,options:.atomic)
        print("Icon catalog checks passed")
    }
}
#else
import SwiftUI
@MainActor enum ChosenIcon {
    // Some signed installations continue reporting nil or the previous icon
    // after a successful change. Never replace an acknowledged choice on activation.
    private static let preference = "icon.confirmed.v2"
    static var name:String {
        IconSelection.resolve(saved:UserDefaults.standard.string(forKey:preference),
                              reported:UIApplication.shared.alternateIconName)
    }
    static func confirm(_ key:String) {
        UserDefaults.standard.set(key,forKey:preference)
        IslandController.shared.iconChanged()
    }
}
struct IconPicker:View {
    @AppStorage("accent") private var accent = Accent.standard
    @State private var active = ChosenIcon.name
    @State private var changing = false
    @State private var details = ""
    @State private var error = false
    @Environment(\.scenePhase) private var phase
    private func preview(_ key:String) -> Image {
        for name in ["Preview-"+key,key+"60@3x",key+"60@2x"] {
            if let path = Bundle.main.path(forResource:name,ofType:"png"),let icon = UIImage(contentsOfFile:path) {
                return Image(uiImage:icon).renderingMode(.original)
            }
        }
        return Image(systemName:"app.fill")
    }
    private var restriction:String? {
        guard #available(iOS 26.1, *) else { return "В этой сборке смена иконки доступна начиная с iOS 26.1." }
        return UIApplication.shared.supportsAlternateIcons ? nil : "Для этой установки iOS не разрешает смену иконки."
    }
    func change(_ key:String) {
        guard restriction == nil,!changing else { return }
        let system = UIApplication.shared.alternateIconName
        // Allow reapplying a previously confirmed choice after re-signing.
        if key == active && (key == "Icon" ? system == nil : system == (key == "Noir" ? "MonoDark" : key)) { return }
        let name = key == "Noir" ? "MonoDark" : key
        if key != "Icon" {
            let icons = Bundle.main.object(forInfoDictionaryKey:"CFBundleIcons") as? [String:Any]
            let variants = icons?["CFBundleAlternateIcons"] as? [String:Any]
            guard variants?[name] != nil,
                  FileManager.default.fileExists(atPath:Bundle.main.bundleURL.appendingPathComponent(name+"60@3x.png").path) else {
                details = "В установленной копии нет ресурсов для этой иконки. Проверьте параметры подписи IPA."
                EventLog.shared.write(.app,"Нет ресурсов сменной иконки",failed:true)
                error = true
                return
            }
        }
        changing = true
        UIApplication.shared.setAlternateIconName(key == "Icon" ? nil : name) { problem in
            DispatchQueue.main.async {
                changing = false
                if let issue = problem as NSError? {
                    details = "\(issue.localizedDescription) (\(issue.domain), код \(issue.code))"
                    EventLog.shared.write(.app,"Ошибка смены иконки",error:issue)
                    error = true
                    active = ChosenIcon.name
                } else {
                    ChosenIcon.confirm(key)
                    active = key
                    EventLog.shared.write(.app,"iOS приняла смену иконки")
                }
            }
        }
    }
    var body:some View {
        List {
            Section {
            ForEach(palettes.indices,id:\.self) { i in
                let entry = palettes[i]
                Button { change(entry.name) } label: {
                    HStack(spacing:16) {
                        preview(entry.name).resizable().frame(width:58,height:58)
                            .clipShape(RoundedRectangle(cornerRadius:13,style:.continuous))
                            .overlay(RoundedRectangle(cornerRadius:13).stroke(Color.primary.opacity(0.15)))
                        Text(entry.label).foregroundStyle(entry.name == active ? Accent.color(accent) : Color.primary)
                        Spacer()
                        if entry.name == active { Image(systemName:"checkmark.circle.fill").font(.title2).foregroundStyle(Accent.color(accent)) }
                    }.frame(minHeight:68).contentShape(Rectangle())
                }.disabled(changing || restriction != nil).accessibilityAddTraits(active == entry.name ? .isSelected : [])
            }
            } footer: { if let restriction { Text(restriction) } }
        }.oledSurface().navigationTitle("Иконка приложения").navigationBarTitleDisplayMode(.inline)
        .onChange(of:phase) { _,state in if state == .active && !changing { active = ChosenIcon.name } }
        .alert("Не удалось сменить иконку",isPresented:$error) { Button("Закрыть") {} } message: { Text(details) }
    }
}
#endif
