import SwiftUI

struct ContrastToggle:ToggleStyle {
    let color:Color
    let white:Bool
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration:Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing:14) {
                configuration.label.foregroundStyle(.tint)
                Spacer(minLength:0)
                Capsule()
                    .fill(configuration.isOn ? color : Color(white:0.34))
                    .frame(width:56,height:28)
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.18),lineWidth:1))
                    .overlay(alignment:configuration.isOn ? .trailing : .leading) {
                        Capsule().fill(configuration.isOn && white ? Color.black : Color.white)
                            .frame(width:32,height:24).padding(2)
                    }
                    .overlay(alignment:configuration.isOn ? .leading : .trailing) {
                        if UIAccessibility.isOnOffSwitchLabelsEnabled {
                            if configuration.isOn { Capsule().fill(Color.black.opacity(0.82)).frame(width:1.2,height:9).padding(.leading,11) }
                            else { Circle().stroke(Color.white.opacity(0.75),lineWidth:1).frame(width:8,height:8).padding(.trailing,7) }
                        }
                    }
                    .animation(.easeInOut(duration:0.16),value:configuration.isOn)
            }.frame(minHeight:36).contentShape(Rectangle()).opacity(enabled ? 1 : 0.46)
        }.buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn:configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

struct LayoutOptions:View {
    @AppStorage("searchList") var rows = false
    @AppStorage("searchColumns") var columns = 3
    @AppStorage("accent") var accent = Accent.standard
    @AppStorage("chapterStyle") var style = 0
    var chapters:Bool = false
    var color:Color { Accent.color(accent) }
    var selected:Int { rows ? 1 : columns }
    var body:some View {
        List {
            if chapters {
                Section {
                    ForEach(0..<3,id:\.self) { i in
                        Button { style = i } label: {
                            VStack(alignment:.leading,spacing:10) {
                                HStack {
                                    Text(ChapterPreview.names[i]).font(.headline)
                                    Spacer()
                                    Image(systemName:style == i ? "checkmark.circle.fill" : "circle")
                                }.foregroundStyle(style == i ? color : Color.secondary)
                                ChapterPreview(index:i)
                            }.padding(.vertical,8).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(style == i ? .isSelected : [])
                    }
                } header: { Text("Вид оглавления") }
            } else {
                Section {
                    HStack(alignment:.top,spacing:6) {
                        ForEach([2,3,1],id:\.self) { count in
                            Button {
                                if count != 1 { columns = count }
                                rows = count == 1
                            } label: {
                                VStack(spacing:11) {
                                    mini(count)
                                    Text(count == 1 ? "Список" : "\(count) столбца")
                                        .font(.subheadline).minimumScaleFactor(0.7).lineLimit(1)
                                    Image(systemName:selected == count ? "checkmark.circle.fill" : "circle").font(.title3)
                                }
                                .foregroundStyle(selected == count ? color : Color.secondary)
                                .frame(maxWidth:.infinity).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(selected == count ? .isSelected : [])
                        }
                    }.padding(.vertical,8)
                } header: { Text("Расположение тайтлов") } footer: {
                    Text("По умолчанию в ряд помещаются три обложки. При увеличенном размере текста для универсального доступа включается список.")
                }
            }
        }.navigationTitle(chapters ? "Список глав" : "Отображение поиска")
        .navigationBarTitleDisplayMode(.inline)
    }
    func mini(_ count:Int) -> some View {
        VStack(spacing:2) {
            ForEach(0..<(count == 2 ? 3 : 4),id:\.self) { index in
                HStack(spacing:2) {
                    if count == 1 {
                        RoundedRectangle(cornerRadius:1.7).frame(width:10)
                        VStack(spacing:2) {
                            Capsule().frame(height:2)
                            Capsule().frame(height:2).opacity(0.6)
                        }
                    } else {
                        ForEach(0..<count,id:\.self) { _ in RoundedRectangle(cornerRadius:1.6) }
                    }
                }.opacity(index == (count == 2 ? 2 : 3) ? 0.48 : 1)
            }
        }.padding(.horizontal,4).padding(.vertical,9).frame(width:39,height:79)
            .overlay(RoundedRectangle(cornerRadius:9).stroke(lineWidth:2))
    }
}
struct ChapterPreview:View {
    static let names = ["Компактный","Подробный","Карточки"]
    let index:Int
    var body:some View {
        VStack(spacing:7) {
            ForEach([12,11],id:\.self) { n in
                HStack(spacing:10) {
                    if index == 2 {
                        Text("\(n)").font(.headline).frame(width:39,height:42).background(.tint.opacity(0.16),in:RoundedRectangle(cornerRadius:8)).foregroundStyle(.tint)
                    }
                    VStack(alignment:.leading,spacing:3) {
                        Text("Том 1 · Глава \(n) — \(n == 12 ? "Возвращение" : "Встреча")").lineLimit(1)
                            .font(index == 0 ? .subheadline : .headline)
                        Text("22.12.2026 · Перевод").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if index != 0 { Image(systemName:"arrow.down.circle").foregroundStyle(.tint) }
                }.padding(index == 2 ? 9 : 0).background(Color.white.opacity(index == 2 ? 0.06 : 0),in:RoundedRectangle(cornerRadius:11))
                if n == 12 && index != 2 { Divider() }
            }
        }.foregroundStyle(Color.primary).multilineTextAlignment(.leading)
    }
}

enum PaperColor {
    static func resolve(_ index:Int) -> UIColor {
        switch index {
        case 1:return .black
        case 2:return UIColor(white:0.16,alpha:1)
        case 3:return .white
        default:return .systemBackground
        }
    }
}

private struct ReaderPreferences:View {
    @AppStorage("reader.background") private var paper = 0
    @AppStorage("reader.gap") private var gap = 0
    @AppStorage("reader.tapEdges") private var edges = false
    @AppStorage("reader.counter") private var counter = false
    @AppStorage("reader.awake") private var awake = false
    @AppStorage("reader.startHidden") private var startHidden = false
    @AppStorage("reader.mode") private var mode = 0
    var body:some View {
        Section("Страницы") {
            Picker("Цвет фона",selection:$paper) {
                Text("Как в приложении").tag(0)
                Text("Чёрный").tag(1)
                Text("Графитовый").tag(2)
                Text("Белый").tag(3)
            }
            if mode == 0 {
                Picker("Промежуток",selection:$gap) {
                    Text("Без отступа").tag(0)
                    ForEach([4,8,16],id:\.self) { value in Text("\(value) пт").tag(value) }
                }
            }
            Toggle("Счётчик страниц",isOn:$counter)
            Toggle("Скрывать панели при открытии",isOn:$startHidden)
        }
        Section {
            Toggle("Листать касанием по краям",isOn:$edges)
        } footer: {
            Text("Нажмите в центре, чтобы показать панели. Для перехода вперёд коснитесь " + (mode == 2 ? "левого" : "правого") + " края экрана.")
        }
        Section {
            Toggle("Не гасить экран",isOn:$awake)
        } footer: {
            Text("Пока глава открыта, экран не блокируется автоматически. Это увеличивает расход заряда.")
        }
    }
}

struct ReadingLayoutOptions:View {
    @AppStorage("reader.mode") private var mode = 0
    @AppStorage("reader.noPrefetch") private var noPrefetch = false
    @AppStorage("noAdvance") private var noAdvance = false
    @AppStorage("accent") private var accent = Accent.standard
    @Environment(\.dynamicTypeSize) private var size
    static let names = ["Лента","Слева направо","Справа налево"]
    static func name(_ i:Int) -> String { names.indices.contains(i) ? names[i] : names[0] }
    private var color:Color { Accent.color(accent) }
    private var caption:String {
        switch mode {
        case 1:return "Листайте влево, чтобы открыть следующую страницу."
        case 2:return "Листайте вправо, как в японской манге."
        default:return "Страницы идут друг за другом по вертикали. Листайте вверх, чтобы читать дальше."
        }
    }
    private func phone(_ index:Int) -> some View {
        VStack(spacing:4) {
            if index == 0 {
                RoundedRectangle(cornerRadius:2).frame(height:13).opacity(0.35)
                Image(systemName:"arrow.down").font(.title3.bold())
                RoundedRectangle(cornerRadius:2).frame(height:17)
            } else {
                RoundedRectangle(cornerRadius:2).frame(height:15).opacity(0.45)
                Image(systemName:index == 1 ? "arrow.right" : "arrow.left").font(.title3.bold())
                HStack(spacing:2) {
                    Rectangle().opacity(index == 1 ? 1 : 0.4)
                    Rectangle().opacity(index == 2 ? 1 : 0.4)
                }.frame(height:15).clipShape(RoundedRectangle(cornerRadius:2))
            }
        }.padding(.horizontal,5).frame(width:40,height:80)
            .overlay(RoundedRectangle(cornerRadius:9,style:.continuous).stroke(lineWidth:2))
            .accessibilityHidden(true)
    }
    private func choice(_ i:Int) -> some View {
        let stack = size.isAccessibilitySize ? AnyLayout(HStackLayout(spacing:16)) : AnyLayout(VStackLayout(spacing:10))
        return Button { mode = i } label: {
            stack {
                phone(i)
                Text(Self.name(i)).font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center).lineLimit(2,reservesSpace:true).minimumScaleFactor(0.75)
                if size.isAccessibilitySize { Spacer(minLength:0) }
                Image(systemName:mode == i ? "checkmark.circle.fill" : "circle").font(.title3)
            }
            .foregroundStyle(mode == i ? color : Color.secondary)
            .frame(maxWidth:.infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(Self.name(i)).accessibilityAddTraits(mode == i ? .isSelected : [])
    }
    var body:some View {
        List {
            Section {
                let stack = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:20)) : AnyLayout(HStackLayout(alignment:.top,spacing:6))
                stack { ForEach(0..<3,id:\.self) { i in choice(i) } }.padding(.vertical,10)
            } header: { Text("Направление чтения") } footer: { Text(caption) }
            ReaderPreferences()
            Section {
                Toggle("Переход к следующей главе",isOn:Binding(get:{!noAdvance},set:{noAdvance = !$0}))
            } footer: {
                Text("После последней страницы пролистайте ещё раз, чтобы открыть следующую главу. Кнопки перехода доступны в любом режиме.")
            }
            Section {
                Toggle("Предзагрузка следующей главы",isOn:Binding(get:{!noPrefetch},set:{noPrefetch = !$0}))
            } footer: {
                Text("После открытия первой страницы следующая глава начнёт загружаться в кеш. Предзагрузка расходует трафик и отключена при чтении офлайн и в приватном режиме.")
            }
        }
        .toggleStyle(ContrastToggle(color:Accent.fill(accent),white:accent == 0))
        .navigationTitle("Режим чтения").navigationBarTitleDisplayMode(.inline)

    }
}

// Keep the selected tab in sync when a tab's navigation stack is reused by UIKit.
struct WindowAccent:UIViewRepresentable {
    let index:Int
    let tab:Int
    @Environment(\.colorScheme) var scheme
    final class Anchor:UIView {
        var accent:UIColor = .label
        override func didMoveToWindow() { super.didMoveToWindow(); apply() }
        func apply() {
            guard let window else { return }
            window.tintColor = accent
            func visit(_ controller:UIViewController) {
                if let tabs = controller as? UITabBarController { tabs.tabBar.tintColor = accent }
                for child in controller.children { visit(child) }
            }
            if let root = window.rootViewController { visit(root) }
        }
    }
    func makeUIView(context:Context) -> Anchor {
        let v = Anchor()
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ uiView:Anchor,context:Context) {
        let traits = UITraitCollection(userInterfaceStyle:scheme == .dark ? .dark : .light)
        uiView.accent = UIColor(Accent.color(index)).resolvedColor(with:traits)
        DispatchQueue.main.async { [weak uiView] in uiView?.apply() }
    }
}

struct AccentSegments:View {
    let title:String
    let options:[String]
    @Binding var selection:Int
    @AppStorage("accent") private var accent = Accent.standard
    @Environment(\.dynamicTypeSize) private var size
    var body:some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:2)) : AnyLayout(HStackLayout(spacing:2))
        layout {
            ForEach(options.indices,id:\.self) { i in
                Button {
                    withAnimation(.easeOut(duration:0.14)) { selection = i }
                } label: {
                    Text(options[i]).font(.subheadline.weight(selection == i ? .semibold : .regular))
                        .foregroundStyle(selection == i ? Accent.color(accent) : Color.primary)
                        .padding(.horizontal,4).frame(maxWidth:.infinity,minHeight:34)
                        .background(selection == i ? Accent.color(accent).opacity(0.16) : Color.clear,in:RoundedRectangle(cornerRadius:15))
                        .overlay { if selection == i { RoundedRectangle(cornerRadius:15).strokeBorder(Accent.color(accent).opacity(0.55),lineWidth:1) } }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selection == i ? .isSelected : [])
            }
        }.padding(3).background(Color(uiColor:.tertiarySystemFill),in:RoundedRectangle(cornerRadius:18))
        .accessibilityElement(children:.contain).accessibilityLabel(title)
    }
}
