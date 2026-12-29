import Foundation
#if PROFILE_TESTS
typealias Object = [String:Any]
#endif

// The displacement is a fraction of the crop square, independent of screen size.
struct AvatarCrop:Equatable {
    var turns = 0
    var reflected = false
    var scale:CGFloat = 1
    var offset = CGSize.zero
    func limit(_ size:CGSize) -> CGFloat { min(8,max(1,min(size.width,size.height)/120)) }
    func imageSize(_ source:CGSize,side:CGFloat) -> CGSize {
        let factor = side * scale / min(source.width,source.height)
        return CGSize(width:source.width*factor,height:source.height*factor)
    }
    func adjusted(_ source:CGSize,magnification:CGFloat = 1,drag:CGSize = .zero) -> AvatarCrop {
        var next = self
        next.scale = min(limit(source),max(1,scale*magnification))
        let ratio = next.scale/scale
        let image = next.imageSize(source,side:1)
        let horizontal = turns % 2 == 0 ? image.width : image.height
        let vertical = turns % 2 == 0 ? image.height : image.width
        func clamp(_ value:CGFloat,_ extent:CGFloat) -> CGFloat {
            let bound = max(0,(extent-1)/2)
            return min(bound,max(-bound,value))
        }
        next.offset = CGSize(width:clamp(offset.width*ratio+drag.width,horizontal),
                             height:clamp(offset.height*ratio+drag.height,vertical))
        return next
    }
    mutating func rotate() {
        turns = (turns + (reflected ? 3 : 1)) % 4
        offset = CGSize(width:-offset.height,height:offset.width)
    }
    mutating func flip() {
        reflected.toggle()
        offset.width = -offset.width
    }
}

struct ProfileFields:Equatable {
    let uid:Int
    let name:String
    let gender:Int
    let about:String
    let avatar:String?
    init?(_ data:Object,uid:Int) {
        guard number(data["id"]) == uid,let name = data["username"] as? String,
              let gender = number((data["gender"] as? Object)?["id"]) ?? number(data["gender"]),
              data["about"] is String || data["about"] is NSNull else { return nil }
        self.uid = uid
        self.name = name
        self.gender = gender
        self.about = data["about"] as? String ?? ""
        self.avatar = (data["avatar"] as? Object)?["filename"] as? String
    }
    func payload(name:String,about:String,photo:String?) -> Object {
        var data:Object = ["update_type":"info","username":name,"gender":gender,"about":about]
        if let photo { data["avatar"] = photo }
        return data
    }
    static func multipart(_ jpeg:Data,boundary:String) -> Data {
        var data = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"content\"; filename=\"avatar.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        data.append(jpeg)
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return data
    }
}

#if PROFILE_TESTS
@main enum ProfileChecks {
    static func main() {
        let row:Object = ["id":7,"username":"Тест","gender":["id":0],"about":NSNull()]
        precondition(ProfileFields(row,uid:8) == nil)
        let fields = ProfileFields(row,uid:7)!
        let edit = fields.payload(name:"Новое",about:"Описание",photo:nil)
        precondition(edit["avatar"] == nil && edit["cover"] == nil && edit["gender"] as? Int == 0)
        let photo = fields.payload(name:fields.name,about:fields.about,photo:"photo.jpg")
        precondition(photo["avatar"] as? String == "photo.jpg" && photo["username"] as? String == "Тест")
        let bytes = ProfileFields.multipart(Data("image".utf8),boundary:"test")
        let part = String(decoding:bytes,as:UTF8.self)
        precondition(part.contains("name=\"content\"") && part.hasSuffix("\r\n\r\nimage\r\n--test--\r\n"))
        let source = CGSize(width:1200,height:600)
        var crop = AvatarCrop().adjusted(source,drag:CGSize(width:50,height:5))
        precondition(crop.offset == CGSize(width:0.5,height:0))
        crop.rotate()
        precondition(crop.offset == CGSize(width:0,height:0.5))
        crop.flip()
        crop = crop.adjusted(source,magnification:20,drag:CGSize(width:-30,height:30))
        precondition(crop.scale == 5 && crop.offset == CGSize(width:-2,height:4.5))
        crop = crop.adjusted(source,magnification:0.01)
        precondition(crop.scale == 1 && crop.offset.width == 0 && crop.offset.height == 0.5)
        let initial = crop
        for _ in 0..<4 { crop.rotate() }
        precondition(crop == initial)
        crop.flip(); crop.flip()
        precondition(crop == initial)
        print("Avatar crop, scale, rotation and reflection checks passed")
        print("Profile edit and avatar request checks passed")
    }
}
#else
import PhotosUI
import SwiftUI
import ImageIO

@MainActor private extension Service {
    func profileFields(_ uid:Int) async throws -> ProfileFields {
        guard user == uid,!Privacy.isOn else { throw Problem("Профиль недоступен.") }
        let reply = try await request("/user/\(uid)",fields:["about","gender","background"])
        guard user == uid,let data = reply["data"] as? Object,let result = ProfileFields(data,uid:uid) else {
            throw Problem("Не удалось получить все поля профиля. Изменения не отправлены.")
        }
        return result
    }
    func saveFields(_ original:ProfileFields,name:String,about:String,jpeg:Data?) async throws {
        let uid = original.uid
        let latest = try await profileFields(uid)
        guard latest == original else { throw Problem("Профиль уже изменился. Откройте настройки профиля заново.") }
        var photo:String?
        if let jpeg {
            let result = try await request("/upload/image/avatar",profileID:uid,jpeg:jpeg)
            guard let file = (result["data"] as? Object)?["filename"] as? String,!file.isEmpty else {
                throw Problem("Сервер не подтвердил загрузку аватара.")
            }
            photo = file
        }
        try Task.checkCancellation()
        let body = original.payload(name:name,about:about,photo:photo)
        let reply = try await request("/user/\(uid)",body:body,profileID:uid)
        guard user == uid,let result = reply["data"] as? Object,number(result["id"]) == uid,
              let saved = result["username"] as? String else {
            throw Problem("Сервер не подтвердил изменения. Обновите профиль перед повтором.")
        }
        self.name = saved
        if let path = (result["avatar"] as? Object)?["url"] as? String,path.hasPrefix("https://") {
            avatar = URL(string:path)
        }
    }
}

struct EditAccount:View {
    let uid:Int
    let photoOnly:Bool
    @EnvironmentObject private var api:Service
    @Environment(\.dismiss) private var dismiss
    @AppStorage("privateReading") private var incognito = false
    @State private var baseline:ProfileFields?
    @State private var name = ""
    @State private var about = ""
    @State private var picker:PhotosPickerItem?
    @State private var jpeg:Data?
    @State private var issue:String?
    @State private var busy = false
    @State private var processing = false
    @State private var confirm = false
    @State private var attempt = 0

    private var trimmed:String { name.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var changed:Bool {
        guard let baseline,!trimmed.isEmpty else { return false }
        return photoOnly ? jpeg != nil : trimmed != baseline.name || about != baseline.about
    }
    @State private var draft:AvatarDraft?
    @State private var editing:AvatarDraft?
    private nonisolated static func decodePhoto(_ input:Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(input as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:2048
              ] as CFDictionary) else { throw Problem("Выберите другое изображение.") }
        let side = min(image.width,image.height)
        guard side >= 120 else { throw Problem("Нужно изображение минимум 120 × 120 пикселей.") }
        return image
    }
    var body:some View {
        Form {
            if let message = issue {
                Section {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                    if baseline == nil { AccentButton("Повторить") { attempt += 1 } }
                }
            }
            if baseline != nil {
                if photoOnly {
                    Section {
                        HStack {
                            Spacer()
                            Group {
                                if let jpeg,let image = UIImage(data:jpeg) { Image(uiImage:image).resizable().scaledToFill() }
                                else { BookCover(url:api.avatar) }
                            }.frame(width:128,height:128).clipShape(Circle())
                            Spacer()
                        }
                        PhotosPicker(selection:$picker,matching:.images) { AccentRow("Выбрать фото",systemImage:"photo") }
                        if let draft {
                            AccentButton("Изменить кадр",systemImage:"crop") { editing = draft }.disabled(processing)
                        }
                        if processing { ProgressView() }
                    } footer: { Text("После выбора фото настройте кадр. Пока вы не нажмёте «Сохранить», аватар в профиле останется прежним.") }
                } else {
                    Section("Имя пользователя") { TextField("Имя",text:$name).autocorrectionDisabled().textInputAutocapitalization(.never) }
                    Section("О себе") { TextField("Описание",text:$about,axis:.vertical).lineLimit(4...12) }
                }
                Section {
                    AccentButton("Сохранить") { confirm = true }.disabled(!changed || processing || api.online != true)
                    if busy { ProgressView("Сохранение…") }
                    if api.online == false { Text(ConnectionNotice.offline).foregroundStyle(.secondary) }
                }
            } else if issue == nil { ProgressView("Загрузка профиля…") }
        }
        .disabled(busy).oledSurface()
        .navigationTitle(photoOnly ? "Аватар" : "Редактирование профиля").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy)
        .task(id:attempt) {
            issue = nil
            do {
                let current = try await api.profileFields(uid)
                name = current.name
                about = current.about
                baseline = current
            } catch { issue = api.explain(error) }
        }
        .task(id:picker) {
            guard let picker else { return }
            processing = true
            issue = nil
            defer { if !Task.isCancelled { processing = false; self.picker = nil } }
            do {
                guard let data = try await picker.loadTransferable(type:Data.self) else { throw Problem("Не удалось прочитать фото.") }
                try Task.checkCancellation()
                let image = try await Task.detached(priority:.userInitiated) { try Self.decodePhoto(data) }.value
                try Task.checkCancellation()
                editing = AvatarDraft(image:image)
            } catch { if !Task.isCancelled { issue = "Не удалось подготовить фото. Выберите другое изображение размером от 120 × 120." } }
        }
        .fullScreenCover(item:$editing) { photo in
            AvatarEditor(photo:photo) { result,bytes in
                draft = result
                jpeg = bytes
                issue = nil
            }
        }
        .onChange(of:api.user) { _,user in if user != uid { dismiss() } }
        .onChange(of:incognito) { _,value in if value { dismiss() } }
        .alert(photoOnly ? "Заменить аватар на MangaLib?" : "Сохранить профиль на MangaLib?",isPresented:$confirm) {
            Button("Отмена",role:.cancel) {}
            Button("Сохранить") {
                guard let baseline,!busy,changed else { return }
                busy = true
                issue = nil
                Task {
                    defer { busy = false }
                    do {
                        try await api.saveFields(baseline,name:photoOnly ? baseline.name : trimmed,about:about,jpeg:jpeg)
                        dismiss()
                    } catch { issue = api.explain(error) }
                }
            }
        }
    }
}

private struct AvatarDraft:Identifiable {
    let id = UUID()
    let image:CGImage
    var crop = AvatarCrop()
    var size:CGSize { CGSize(width:image.width,height:image.height) }
    @MainActor func render() -> Data {
        let side = min(512,floor(min(size.width,size.height)/crop.scale))
        let bounds = CGRect(x:0,y:0,width:side,height:side)
        let dimensions = crop.imageSize(size,side:side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size:bounds.size,format:format).jpegData(withCompressionQuality:0.92) { renderer in
            UIColor.white.setFill()
            renderer.fill(bounds)
            let ctx = renderer.cgContext
            ctx.interpolationQuality = .high
            ctx.translateBy(x:side*(0.5+crop.offset.width),y:side*(0.5+crop.offset.height))
            ctx.scaleBy(x:crop.reflected ? -1 : 1,y:1)
            ctx.rotate(by:CGFloat(crop.turns) * .pi / 2)
            UIImage(cgImage:image).draw(in:CGRect(x:-dimensions.width/2,y:-dimensions.height/2,
                                                  width:dimensions.width,height:dimensions.height))
        }
    }
}

private struct AvatarEditor:View {
    @State private var photo:AvatarDraft
    @GestureState private var drag = CGSize.zero
    @GestureState private var zoom:CGFloat = 1
    @Environment(\.dismiss) private var dismiss
    @AppStorage("accent") private var index = Accent.standard
    let done:(AvatarDraft,Data)->Void
    init(photo:AvatarDraft,done:@escaping (AvatarDraft,Data)->Void) {
        _photo = State(initialValue:photo)
        self.done = done
    }
    private func frameView(_ side:CGFloat) -> some View {
        func units(_ offset:CGSize) -> CGSize { CGSize(width:offset.width/side,height:offset.height/side) }
        let crop = photo.crop.adjusted(photo.size,magnification:zoom,drag:units(drag))
        let size = crop.imageSize(photo.size,side:side)
        let pan = DragGesture(minimumDistance:1)
            .updating($drag) { value,state,_ in state = value.translation }
            .onEnded { value in photo.crop = photo.crop.adjusted(photo.size,drag:units(value.translation)) }
        let pinch = MagnifyGesture()
            .updating($zoom) { value,state,_ in state = value.magnification }
            .onEnded { value in photo.crop = photo.crop.adjusted(photo.size,magnification:value.magnification) }
        return ZStack {
            Color.white
            Image(decorative:photo.image,scale:1).resizable().frame(width:size.width,height:size.height)
                .rotationEffect(.degrees(Double(crop.turns)*90))
                .scaleEffect(x:crop.reflected ? -1 : 1,y:1)
                .offset(x:crop.offset.width*side,y:crop.offset.height*side)
            Color.black.opacity(0.58).overlay(Circle().blendMode(.destinationOut)).compositingGroup()
            Circle().strokeBorder(.white.opacity(0.9),lineWidth:1)
        }.frame(width:side,height:side).clipped().contentShape(Rectangle())
            .gesture(pan.simultaneously(with:pinch)).accessibilityLabel("Кадр аватара")
    }
    private var controls:some View {
        VStack(spacing:16) {
            Text("Переместите фото и измените масштаб двумя пальцами. В круге видно, как будет выглядеть аватар.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            let limit = photo.crop.limit(photo.size)
            if limit > 1 {
                HStack {
                    Image(systemName:"minus.magnifyingglass")
                    Slider(value:Binding(get:{ photo.crop.scale },set:{ value in
                        photo.crop = photo.crop.adjusted(photo.size,magnification:value/photo.crop.scale)
                    }),in:1...limit).accessibilityLabel("Масштаб")
                    Image(systemName:"plus.magnifyingglass")
                }
            }
            HStack(spacing:24) {
                Button { photo.crop.rotate() } label: { Image(systemName:"rotate.right").frame(width:44,height:44) }.accessibilityLabel("Повернуть на 90 градусов")
                Button { photo.crop.flip() } label: { Image(systemName:"arrow.left.and.right.righttriangle.left.righttriangle.right").frame(width:44,height:44) }.accessibilityLabel("Отразить по горизонтали")
                Button("Сбросить") { photo.crop = AvatarCrop() }.disabled(photo.crop == AvatarCrop())
            }.buttonStyle(.borderless)
        }.padding(.horizontal,16).frame(maxWidth:480)
    }
    var body:some View {
        NavigationStack {
            GeometryReader { area in
                let wide = area.size.width > area.size.height * 1.25
                let side = max(1,min(540,wide ? area.size.width*0.49 : area.size.width-24,
                                     wide ? area.size.height-12 : area.size.height*0.62))
                let layout = wide ? AnyLayout(HStackLayout(spacing:8)) : AnyLayout(VStackLayout(spacing:16))
                layout {
                    frameView(side)
                    ScrollView { controls }.scrollBounceBehavior(.basedOnSize)
                }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(.vertical,6)
            }.navigationTitle("Кадрирование").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { AccentButton("Отмена") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    AccentButton("Готово") { done(photo,photo.render()); dismiss() }
                }
            }
        }.tint(Accent.color(index))
    }
}
#endif
