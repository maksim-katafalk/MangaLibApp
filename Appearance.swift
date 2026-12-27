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
                configuration.label.foregroundStyle(Color.primary)
                Spacer(minLength:0)
                Capsule()
                    .fill(configuration.isOn ? color : Color(white:0.34))
                    .frame(width:56,height:28)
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
            }.frame(minHeight:33).contentShape(Rectangle()).opacity(enabled ? 1 : 0.46)
        }.buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn:configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

struct LayoutOptions:View {
    @AppStorage("searchList") var rows = false
    @AppStorage("searchColumns") var columns = 3
    @AppStorage("accent") var accent = 0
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
        .navigationBarTitleDisplayMode(.inline).scrollContentBackground(.hidden).background(Color.black)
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
