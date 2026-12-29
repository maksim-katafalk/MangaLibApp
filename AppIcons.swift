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
            for (file,size) in [("60@2x",120),("60@3x",180),("76",76),("76@2x",152),("83.5@2x",167)] {
                let ctx = context(size)
                ctx.interpolationQuality = .high
                ctx.draw(source,in:CGRect(x:0,y:0,width:size,height:size))
                let url = root.appendingPathComponent(palette.name+file+".png")
                let out = CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!
                CGImageDestinationAddImage(out,ctx.makeImage()!,nil)
                precondition(CGImageDestinationFinalize(out))
                if size == 180 {
                    try Data(contentsOf:url).write(to:root.appendingPathComponent("Preview-"+palette.name+".png"))
                }
            }
            // The picker and Live Activity still use the small previews.
            // Home Screen variants must go through the iOS catalog compiler.
            let name = palette.name == "Icon" ? "AppIcon" : palette.name
            let catalog = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
            let set = catalog.appendingPathComponent(name+".appiconset",isDirectory:true)
            try FileManager.default.createDirectory(at:set,withIntermediateDirectories:true)
            let ctx = context(1024)
            ctx.interpolationQuality = .high
            ctx.draw(source,in:CGRect(x:0,y:0,width:1024,height:1024))
            let artwork = ctx.makeImage()!
            let variants = name == "Noir" ? ["","dark","tinted"] : [""]
            var assets:[[String:Any]] = []
            for appearance in variants {
                let filename = name + (appearance.isEmpty ? "" : "-"+appearance) + ".png"
                let target = set.appendingPathComponent(filename)
                let out = CGImageDestinationCreateWithURL(target as CFURL,"public.png" as CFString,1,nil)!
                CGImageDestinationAddImage(out,artwork,nil)
                precondition(CGImageDestinationFinalize(out))
                var entry:[String:Any] = ["filename":filename,"idiom":"universal","platform":"ios","size":"1024x1024"]
                if !appearance.isEmpty { entry["appearances"] = [["appearance":"luminosity","value":appearance]] }
                assets.append(entry)
            }
            let info:[String:Any] = ["author":"xcode","version":1]
            let contents:[String:Any] = ["images":assets,"info":info]
            try JSONSerialization.data(withJSONObject:contents).write(to:set.appendingPathComponent("Contents.json"))
            if name == "AppIcon" {
                try JSONSerialization.data(withJSONObject:["info":info]).write(to:catalog.appendingPathComponent("Contents.json"))
            }
        }
        print("Generated icon sources and previews")
    }
}
#else
import SwiftUI
@MainActor enum ChosenIcon {
    static var name:String {
        let current = UIApplication.shared.alternateIconName ?? ""
        return palettes.first(where: { $0.name == current || $0.name+"60" == current || $0.name+"60x60" == current })?.name ?? "Icon"
    }
}
struct IconPicker:View {
    @AppStorage("accent") private var accent = Accent.standard
    @State private var active = ChosenIcon.name
    @State private var changing = false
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
        guard restriction == nil,key != active,!changing else { return }
        guard UIApplication.shared.supportsAlternateIcons else { EventLog.shared.write(.app,"Замена иконки недоступна",failed:true); error = true; return }
        changing = true
        UIApplication.shared.setAlternateIconName(key == "Icon" ? nil : key) { problem in
            DispatchQueue.main.async {
                changing = false
                error = problem != nil
                if let problem {
                    EventLog.shared.write(.app,"Ошибка смены иконки",error:problem)
                } else {
                    // Only mark the system-confirmed selection. A local
                    // preference can outlive a reinstall or a failed switch.
                    active = key
                    Task { @MainActor in
                        try? await Task.sleep(for:.milliseconds(800))
                        guard !changing,active == key else { return }
                        let actual = ChosenIcon.name
                        active = actual
                        IslandController.shared.iconChanged()
                        if actual != key {
                            EventLog.shared.write(.app,"iOS не подтвердила смену иконки",failed:true)
                            error = true
                        } else { EventLog.shared.write(.app,"iOS подтвердила смену иконки") }
                    }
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
        .alert("Не удалось сменить иконку",isPresented:$error) { Button("Закрыть") {} } message: { Text("Проверьте, сохранил ли установщик дополнительные иконки при подписи.") }
    }
}
#endif
