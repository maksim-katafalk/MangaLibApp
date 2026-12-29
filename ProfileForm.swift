import Foundation
#if PROFILE_TESTS
typealias Object = [String:Any]
#endif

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
    private static func square(_ input:Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(input as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:2048
              ] as CFDictionary) else { throw Problem("Выберите другое изображение.") }
        let side = min(image.width,image.height)
        guard side >= 120 else { throw Problem("Нужно изображение минимум 120 × 120 пикселей.") }
        let rect = CGRect(x:(image.width-side)/2,y:(image.height-side)/2,width:side,height:side)
        guard let cropped = image.cropping(to:rect) else { throw Problem("Не удалось обрезать фото.") }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let length = CGFloat(min(512,side))
        let size = CGSize(width:length,height:length)
        return UIGraphicsImageRenderer(size:size,format:format).jpegData(withCompressionQuality:0.9) { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin:.zero,size:size))
            UIImage(cgImage:cropped).draw(in:CGRect(origin:.zero,size:size))
        }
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
                        if processing { ProgressView() }
                    } footer: { Text("На аватар попадёт квадрат по центру фото. Будет отправлено статичное изображение без исходных метаданных.") }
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
            jpeg = nil
            issue = nil
            defer { if !Task.isCancelled { processing = false } }
            do {
                guard let data = try await picker.loadTransferable(type:Data.self) else { throw Problem("Не удалось прочитать фото.") }
                try Task.checkCancellation()
                jpeg = try Self.square(data)
            } catch { if !Task.isCancelled { issue = "Не удалось подготовить фото. Выберите другое изображение размером от 120 × 120." } }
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
#endif
