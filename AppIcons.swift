import Foundation

private let palettes:[(name:String,label:String,rgb:UInt32,background:UInt32)] = [
    ("Icon","MangaLib",0,0), ("Noir","Белая на чёрном",0xffffff,0),
    ("Paper","Чёрная на белом",0,0xffffff), ("Ember","Оранжевая на чёрном",0xff9000,0),
    ("Sun","Чёрная на оранжевом",0x000000,0xff9200), ("Classic","Классическая",0,0)
]

#if ICON_BUILD
import CoreGraphics
import ImageIO

@main enum GenerateAppIcons {
    static func main() throws {
        precondition(palettes.map{$0.name} == IslandBadge.keys)
        for option in palettes {
            let badge = IslandBadge(key:option.name,revision:17)
            let data = try JSONEncoder().encode(badge)
            let restored = try JSONDecoder().decode(IslandBadge.self,from:data)
            precondition(restored == badge && restored != IslandBadge(key:option.name))
            precondition(IslandBadge.identify(restored.bundleName) == option.name)
            precondition(badge.resource == "Island-" + (option.name == "Noir" ? "MonoDark" : option.name))
            precondition(IslandBadge.resolve(saved:option.name,reported:nil) == option.name)
            precondition(IslandBadge.resolve(saved:option.name,reported:"Paper") == option.name)
        }
        precondition(IslandBadge.resolve(saved:nil,reported:"MonoDark60@3x.png") == "Noir")
        precondition(IslandBadge.resolve(saved:nil,reported:"Ember60x60") == "Ember")
        precondition(IslandBadge.resolve(saved:"missing",reported:"Sun76@2x~ipad.png") == "Sun")
        precondition(IslandBadge.resolve(saved:nil,reported:nil) == "Icon")
        precondition(IslandBadge(key:"MonoDark").resource == "Island-MonoDark")
        precondition(IslandBadge(key:"Noir").resource == "Island-MonoDark")
        precondition(IslandBadge(key:"MonoDark60~iphone@3x.png").resource == "Island-MonoDark")
        print("Icon selection, widget artwork identity and state round trips passed")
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
                let basename = IslandBadge(key:palette.name).bundleName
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
                let basename = IslandBadge(key:item.name).bundleName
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
    // On upgrade a previous build may not have stored the selection. Capture
    // a known system variant while foregrounded, before a background update
    // where UIKit may report nil. An explicit choice wins for this session.
    private static let preference = "icon.confirmed.v2"
    private static var confirmedHere:String?
    static var name:String {
        if let confirmedHere { return confirmedHere }
        return IslandBadge.resolve(saved:UserDefaults.standard.string(forKey:preference),
                                   reported:UIApplication.shared.alternateIconName)
    }
    static func rememberInstalledVariant() {
        guard confirmedHere == nil,
              let key = IslandBadge.identify(UIApplication.shared.alternateIconName),key != "Icon",
              UserDefaults.standard.string(forKey:preference) != key else { return }
        UserDefaults.standard.set(key,forKey:preference)
    }
    static func confirm(_ key:String) {
        confirmedHere = key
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
        if key == active && (key == "Icon" ? system == nil : IslandBadge.identify(system) == key) {
            ChosenIcon.confirm(key)
            return
        }
        let name = IslandBadge(key:key).bundleName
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
