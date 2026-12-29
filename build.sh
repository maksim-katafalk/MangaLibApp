#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=build/Payload/MangaLib.app
widget="$app/PlugIns/MangaLibProgress.appex"
mkdir -p "$app/PlugIns" build/Progress.xcodeproj
# Final checks for the exact release sources. Only this test script differs.
git cat-file -p HEAD | sed -n '/^parent /p'
echo "FINAL Swift source checksum"
shasum -a 256 *.swift | wc -l
LC_ALL=C bash -c 'cat *.swift' | shasum -a 256
echo "expected (C sorting) 219baf6ab240554f4c360ce4c62374243f9582cfe5ffb0f352596c953b8412d6"
# CI runner is disposable. Use only a simulator from the installed runtimes.
xcrun simctl list devices available -j > build/devices.json
device=$(python3 - <<'DEVICES'
import json,re
all_devices=json.load(open("build/devices.json"))["devices"]
for k in sorted([k for k in all_devices if ".iOS-" in k],key=lambda k:list(map(int,re.findall("[0-9]+",k))),reverse=True):
    rows=[d for d in all_devices[k] if d["name"].startswith("iPhone") and d.get("isAvailable") and d["state"]=="Shutdown"]
    if rows:
        print(rows[0]["udid"])
        break
DEVICES
)
if [ -n "$device" ]; then
  xcrun simctl list devices | grep -F "$device" || true
  xcrun simctl bootstatus "$device" -b >build/boot.txt 2>&1 &
  bootpid=$!
fi
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library -DROUTE_TESTS Routes.swift CoverCache.swift ReaderData.swift -o build/RouteChecks
build/RouteChecks
xcrun --sdk macosx swiftc -parse-as-library -DCONNECTIVITY_TESTS Connectivity.swift -o build/ConnectivityChecks
xcrun --sdk macosx swiftc -parse-as-library -DGOOGLE_CLIENT_TESTS GoogleClient.swift -o build/GoogleClientChecks
build/GoogleClientChecks
build/ConnectivityChecks
# Test the production data types without pulling iOS views into the macOS binary.
{
  echo 'import Foundation'
  sed -n '/^typealias Object/,/^}/p' Account.swift
  sed -n '/^struct Book:/,/^}/p' MangaLib.swift
  sed -n '/^struct Mark:/,/^}/p' MangaLib.swift
  sed -n '/^struct BookmarkRecord {/,/^}/p' MangaLib.swift
  sed -n '/^struct Visit:/,/^}/p' Progress.swift
  sed -n '/^struct Followed:/,/^}/p' Background.swift
} > build/SyncTypes.swift
xcrun --sdk macosx swiftc -parse-as-library -DSYNC_TESTS build/SyncTypes.swift ReaderData.swift ActivityData.swift SyncModel.swift LocalRecords.swift -o build/SyncChecks
build/SyncChecks
cp ProgressProject.pbxproj build/Progress.xcodeproj/project.pbxproj
xcrun --sdk macosx swiftc -parse-as-library -DLOG_TESTS EventLog.swift -o build/LogChecks
build/LogChecks
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library -DSWIPE_TESTS SwipeTrace.swift -o build/SwipeChecks
build/SwipeChecks
xcrun --sdk macosx swiftc -parse-as-library -DBATCH_TESTS BatchProgress.swift -o build/BatchChecks
build/BatchChecks
xcrun --sdk macosx swiftc -parse-as-library -DICON_BUILD AppIcons.swift Island.swift -o build/IconTool
xcrun --sdk macosx swiftc -parse-as-library -DLOGIN_TESTS LoginRoute.swift -o build/LoginRouteChecks
build/LoginRouteChecks
xcrun --sdk macosx swiftc -parse-as-library -DREADER_TESTS ReaderData.swift -o build/ReaderChecks
build/ReaderChecks
xcrun --sdk macosx swiftc -parse-as-library -DNEWS_TESTS ReaderData.swift NewsData.swift -o build/NewsChecks
build/NewsChecks
xcrun --sdk macosx swiftc -parse-as-library -DPROFILE_TESTS ReaderData.swift ProfileForm.swift -o build/ProfileChecks
build/ProfileChecks
xcrun --sdk macosx swiftc -parse-as-library -DSEARCH_TESTS SearchData.swift -o build/SearchChecks
build/SearchChecks
xcrun --sdk macosx swiftc -parse-as-library -DACTIVITY_TESTS ActivityData.swift -o build/ActivityChecks
build/ActivityChecks
xcrun --sdk macosx swiftc -parse-as-library -DOCR_TESTS CreditOCR.swift ReaderData.swift -o build/CreditChecks
build/CreditChecks
# Isolated regression probes on the macOS runner. Never shipped in the iOS target.
sed '/^#if SYNC_TESTS/,$d' SyncModel.swift > build/ProbeSync.swift
sed '/^#if BATCH_TESTS/,$d' BatchProgress.swift > build/ProbeBatch.swift
sed '/^#if SWIPE_TESTS/,$d' SwipeTrace.swift > build/ProbeTrace.swift
{
  echo 'import SwiftUI'
  sed -n '/^struct Chapter {/,/^}/p' MangaLib.swift
  sed -n '/^struct SavedChapter:/,/^}/p' Background.swift
  sed -n '/^struct DownloadBatch:/,/^}/p' Downloads.swift
  sed -n '/^@MainActor final class ProgressWriter/,$p' Progress.swift
} > build/ProbeTypes.swift
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library -DSYNC_TESTS build/SyncTypes.swift ReaderData.swift ActivityData.swift -DREGRESSION_TESTS LocalRecords.swift build/Probe*.swift RegressionChecks.swift -o build/RegressionProbes
build/RegressionProbes
# Exercise actual HTTP state transitions with an in-memory transport.
{
 echo 'import SwiftUI'
 echo '@MainActor extension Service {'
 sed -n '/^    func bookmark(_ book:/,/^    }/p; /^    func mark(_ book:/,/^    }/p; /^    private func reserveBookmark(_ book:/,/^    }/p; /^    func update(_ book:/,/^    }/p' MangaLib.swift
 echo '}'
} > build/ServiceSubset.swift
cat > build/Final.swift <<'FINALSWIFT'
import SwiftUI
import Foundation

@MainActor final class EventLog {
    static let shared = EventLog()
    enum Area { case sync }
    func write(_ a:Area,_ message:StaticString,error:Error) {}
}
@MainActor final class Shelf {
    static let shared = Shelf()
    func remember(_ mark:Mark?,_ book:Book,_ uid:Int){}
}
// Only the HTTP service is simulated. The actual request sequence and guards
// are the app's Service.update, .mark, .bookmark and .reserveBookmark.
@MainActor final class Service {
    var user:Int? = 42
    var books:[Book] = []
    var bookmarkWrites = Set<String>()
    var warning:String?
    var page = 2
    var writes = 0
    var failBefore = false, failAfter = false
    func request(_ path:String,body:Object? = nil) async throws -> Object {
        if path == "/auth/me" { return ["data":["id":42]] }
        if path.hasSuffix("/bookmark") {
            return ["data":["user_id":42,"item_id":7,"status":1,"progress":page,"updated_at":"p\(page)"] as Object]
        }
        precondition(path == "/bookmarks")
        if failBefore { failBefore = false; throw Problem("503",retryable:true) }
        let params = body!["bookmark"] as! Object
        page = number(params["progress"])!
        writes += 1
        if failAfter { failAfter = false; throw URLError(.networkConnectionLost) }
        return [:]
    }
}
@MainActor final class Box {
    var value:Mark? = Mark(item:7,status:1,page:2,updated:"p2")
    var binding:Binding<Mark?> { Binding(get:{self.value},set:{self.value = $0}) }
}
@main enum FinalCheck {
    @MainActor static func main() async throws {
        let d = UserDefaults.standard
        for key in ["privateReading","manualOnly","pendingPositions.v1"] { d.removeObject(forKey:key) }
        let uid = 42, origin = UUID().uuidString
        let book = Book(["media":["slug_url":"1-A","name":"A"]])!
        let e = Edition(id:7,order:1,volume:"1",num:"1",branch:2,team:"test")
        let key = CloudSnapshot.placeKey(uid,book.id)
        let q = OfflineSync.shared
        for mode in 0...3 {
            q.forget(uid)
            let writer = ProgressWriter(), api = Service(), box = Box()
            let mark = box.binding
            let p = Spot(7,8)
            p.write(key)
            api.failBefore = mode == 0
            api.failAfter = mode != 0
            writer.offer(api,book,mark,e,p,10)
            writer.flush(api,book,mark)
            for _ in 0..<100 where writer.note == nil { try await Task.sleep(for:.milliseconds(10)) }
            precondition(q.entries.count == 1)
            if mode == 0 {
                for _ in 0..<55 where !q.entries.isEmpty { try await Task.sleep(for:.milliseconds(100)) }
                print("FINAL auto retry 503, no manual drain. Server",api.page,"writes",api.writes,"queue",q.entries.count)
                precondition(api.page == 8 && api.writes == 1 && q.entries.isEmpty && box.value?.page == 8)
            } else if mode == 1 {
                await q.drain(api)
                print("FINAL lost reply, same page. Server",api.page,"writes",api.writes,"queue",q.entries.count)
                precondition(api.writes == 1 && q.entries.isEmpty && box.value?.page == 8)
            } else if mode == 2 {
                // Next settled turn before the first timer, same order as Reading.change
                q.forget(uid,book.id)
                let p9 = Spot(7,9)
                p9.write(key)
                writer.offer(api,book,mark,e,p9,10)
                try await Task.sleep(for:.milliseconds(1700))
                print("FINAL lost reply + advance before retry. Local",Spot.read(key)?.page ?? -1,"server",api.page,"queue",q.entries.count,"notice",writer.note ?? "none")
                let p10 = Spot(7,10)
                p10.write(key)
                writer.offer(api,book,mark,e,p10,10)
                writer.flush(api,book,mark)
                try await Task.sleep(for:.milliseconds(100))
                print("FINAL following turn. Local",Spot.read(key)?.page ?? -1,"server",api.page,"queue",q.entries.count,"writes",api.writes)
            } else {
                api.page = 4
                await q.drain(api)
                precondition(api.writes == 1 && api.page == 4 && q.entries.isEmpty && api.warning != nil)
                print("FINAL protected remote edit and no duplicate POST")
            }
        }
        let stats = ReadingArchive(owner:uid,data:ActivityData(),origin:origin)
        let base = CloudSnapshot(owner:uid,values:[:],history:[],places:[:],pins:[],watches:[],stats:stats)
        let oldBytes = try JSONEncoder().encode(base)
        let old = try CloudSnapshot.decode(oldBytes,owner:uid,origin:origin)
        precondition(old.readerOptions == nil && old.pinVersions == nil && old.removedHistory == nil)
        var a = base, b = base
        for n in 1...180 {
            let item = Book(["media":["slug_url":"\(n)-test","name":"test"]])!
            let v = Visit(book:item,edition:e,page:2,date:Date(timeIntervalSince1970:Double(n)))
            if n % 2 == 0 { a.history.append(v); a.pins.insert(item.id) }
            else { b.history.append(v); b.pins.insert(item.id) }
        }
        let aSent = try a.combined(with:base,base:base,origin:origin)
        let bSent = try b.combined(with:base,base:base,origin:origin)
        let merged = try a.combined(with:bSent,base:base,origin:origin)
        let reverse = try b.combined(with:aSent,base:base,origin:origin)
        precondition(merged == reverse && merged.history.count == 150 && merged.pins.count == 180)
        precondition(merged.history.last?.date == Date(timeIntervalSince1970:31))
        let same = try merged.combined(with:merged,base:merged,origin:origin)
        precondition(same == merged)
        print("FINAL legacy v1 read, two-way merge, newest 150 of 180 retained, 180 pins, idempotent")
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:work) }
        var invalid = LocalIndex<DownloadBatch>(work)
        do { _ = try invalid.load(); preconditionFailure("directory should not decode") } catch {}
        do { try invalid.save([]); preconditionFailure("write after read failure") } catch {}
        print("FINAL blocked writes after read error")
        let url = work.appendingPathComponent("jobs.json")
        var index = LocalIndex<DownloadBatch>(url)
        _ = try index.load()
        let job = DownloadBatch(id:UUID(),owner:uid,book:book,baseline:nil,pending:[],expected:[e.id])
        try index.save([job])
        try Data("[".utf8).write(to:url)
        var after = LocalIndex<DownloadBatch>(url)
        let restored = try after.load()
        precondition(restored.repaired && restored.rows.count == 1)
        var retry = restored.rows[0]
        precondition(retry.missing([]) == [7])
        _ = retry.requeue([],from:[e])
        try after.save([retry])
        let pending = try after.load()
        precondition(pending.rows[0].pending == [e])
        print("FINAL damaged queue, restart and retry retained edition",pending.rows[0].pending[0].id)
        let empty = SavedChapter(id:UUID(),owner:uid,book:book,edition:e,leaves:[])
        let record = try JSONDecoder().decode(SavedChapter.self,from:JSONEncoder().encode(empty))
        print("FINAL zero-page index row. Errors",job.progress([record]).failed,"missing",job.missing([record]).count,"failed jobs",job.failed.count,"pending",job.pending.count)
        print("FINAL completed deterministic probes")
    }
}
FINALSWIFT
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library -DSYNC_TESTS build/SyncTypes.swift ReaderData.swift ActivityData.swift LocalRecords.swift build/Probe*.swift build/ServiceSubset.swift build/Final.swift -o build/FinalProbes
build/FinalProbes
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
ios=(xcrun --sdk iphoneos swiftc -sdk "$sdk" -swift-version 5 -parse-as-library -target arm64-apple-ios18.0 -O)
"${ios[@]}" *.swift -o "$app/MangaLib"
cat > "$app/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
<key>CFBundleExecutable</key><string>MangaLib</string>
<key>CADisableMinimumFrameDurationOnPhone</key><true/>
<key>CFBundleDisplayName</key><string>MangaLib</string>
<key>CFBundleName</key><string>MangaLib</string>
<key>CFBundleIdentifier</key><string>io.github.maksim-katafalk.MangaLibApp</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.9.11</string>
<key>CFBundleVersion</key><string>${GITHUB_RUN_NUMBER:-1}.${GITHUB_RUN_ATTEMPT:-1}</string>
<key>LSRequiresIPhoneOS</key><true/>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>MinimumOSVersion</key><string>18.0</string>
<key>UIBackgroundModes</key><array><string>fetch</string></array>
<key>BGTaskSchedulerPermittedIdentifiers</key><array><string>io.github.maksim-katafalk.MangaLibApp.updates</string><string>io.github.maksim-katafalk.MangaLibApp.statistics</string></array>
<key>NSSupportsLiveActivities</key><true/>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>mangalibapp</string></array></dict></array>
<key>UIApplicationShortcutItems</key><array>
<dict>
<key>UIApplicationShortcutItemType</key><string>reader.downloads</string>
<key>UIApplicationShortcutItemTitle</key><string>Загрузки</string>
<key>UIApplicationShortcutItemIconSymbolName</key><string>arrow.down.circle</string>
</dict>
<dict>
<key>UIApplicationShortcutItemType</key><string>reader.search</string>
<key>UIApplicationShortcutItemTitle</key><string>Поиск</string>
<key>UIApplicationShortcutItemIconSymbolName</key><string>magnifyingglass</string>
</dict>
<dict>
<key>UIApplicationShortcutItemType</key><string>reader.library</string>
<key>UIApplicationShortcutItemTitle</key><string>Библиотека</string>
<key>UIApplicationShortcutItemIconSymbolName</key><string>books.vertical</string>
</dict>
<dict>
<key>UIApplicationShortcutItemType</key><string>reader.history</string>
<key>UIApplicationShortcutItemTitle</key><string>История</string>
<key>UIApplicationShortcutItemIconSymbolName</key><string>clock</string>
</dict>
</array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
<key>CFBundleIconFiles</key><array><string>Icon60</string><string>Icon40</string><string>Icon29</string><string>Icon20</string></array>
</dict></plist>
EOF
# Optionally bundle the project's public iOS OAuth client ID and its callback scheme.
# Existing installs without a configured client can still use the separate setup screen.
python3 - "$app/Info.plist" <<'PYPLIST'
import os, pathlib, plistlib, re, sys
p = pathlib.Path(sys.argv[1])
config = pathlib.Path('GoogleClientID.txt')
client = (os.environ.get('GOOGLE_IOS_CLIENT_ID') or (config.read_text() if config.exists() else '')).strip()
if client:
    if len(client) > 256 or not re.fullmatch(r'[0-9]+-[A-Za-z0-9_-]+[.]apps[.]googleusercontent[.]com', client):
        raise SystemExit('Invalid public iOS OAuth client ID')
    with p.open('rb') as f: content = plistlib.load(f)
    content['GIDClientID'] = client
    content['CFBundleURLTypes'].append({'CFBundleURLSchemes': ['.'.join(reversed(client.split('.')))]})
    with p.open('wb') as f: plistlib.dump(content, f)
    print('Google iOS OAuth configuration included')
PYPLIST
cat > build/Progress.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
<key>CFBundleExecutable</key><string>MangaLibProgress</string>
<key>CFBundleDisplayName</key><string>MangaLib</string>
<key>CFBundleName</key><string>MangaLibProgress</string>
<key>CFBundleIdentifier</key><string>io.github.maksim-katafalk.MangaLibApp.Progress</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleShortVersionString</key><string>0.9.11</string>
<key>CFBundleVersion</key><string>${GITHUB_RUN_NUMBER:-1}.${GITHUB_RUN_ATTEMPT:-1}</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
<key>MinimumOSVersion</key><string>18.0</string>
<key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict></plist>
EOF
xcodebuild -quiet -project build/Progress.xcodeproj -target MangaLibProgress -configuration Release \
  -sdk iphoneos -arch arm64 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CONFIGURATION_BUILD_DIR="$PWD/build/products" OBJROOT="$PWD/build/objects" build
ditto build/products/MangaLibProgress.appex "$widget"
build/IconTool "$app" build/Icons.xcassets
xcrun --sdk iphoneos actool build/Icons.xcassets --compile "$app" \
  --platform iphoneos --minimum-deployment-target 18.0 --target-device iphone --target-device ipad \
  --app-icon AppIcon --alternate-app-icon MonoDark --alternate-app-icon Paper \
  --alternate-app-icon Ember --alternate-app-icon Sun --alternate-app-icon Classic \
  --standalone-icon-behavior all --output-partial-info-plist build/IconInfo.plist \
  --output-format human-readable-text --warnings --notices
python3 - "$app" <<'PYICON'
from pathlib import Path
import plistlib,sys,struct
app = Path(sys.argv[1])
info = plistlib.loads((app/"Info.plist").read_bytes())
catalog = plistlib.loads(Path("build/IconInfo.plist").read_bytes())["CFBundleIcons"]
assert (app/"Assets.car").stat().st_size > 0
assert catalog["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon"
assert set(catalog["CFBundleAlternateIcons"]) == set(info["CFBundleIcons"]["CFBundleAlternateIcons"])
for platform in ("CFBundleIcons","CFBundleIcons~ipad"):
    group = info[platform]
    entries = group["CFBundleAlternateIcons"]
    assert set(entries) == {"MonoDark","Paper","Ember","Sun","Classic"}
    sizes = (["60"] if platform=="CFBundleIcons" else ["60","76","83.5"]) + ["40","29","20"]
    for key,entry in {**entries,"Icon":group["CFBundlePrimaryIcon"]}.items():
        assert entry["CFBundleIconFiles"] == [key + size for size in sizes]
        generated = catalog["CFBundlePrimaryIcon"] if key == "Icon" else catalog["CFBundleAlternateIcons"][key]
        assert entry["CFBundleIconName"] == generated["CFBundleIconName"]
        for suffix,pixels in (("20",20),("20@2x",40),("20@3x",60),("29",29),("29@2x",58),("29@3x",87),
                              ("40",40),("40@2x",80),("40@3x",120),("60",60),("60@2x",120),("60@3x",180),("76",76),("76@2x",152),("83.5@2x",167)):
            data = (app/(key+suffix+".png")).read_bytes()
            assert struct.unpack_from(">II",data,16)==(pixels,pixels)
    print("System icons verified",platform)
PYICON
for key in Icon Noir Paper Ember Sun Classic; do
  base="$key"
  if [ "$key" = Noir ]; then base=MonoDark; fi
  cmp "$app/${base}60@3x.png" "$app/Preview-$key.png"
done
test "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$widget/Info.plist")" = com.apple.widgetkit-extension
test "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" = "$(plutil -extract CFBundleVersion raw "$widget/Info.plist")"
echo 'Widget and preview checks passed'
plutil -lint "$app/Info.plist" "$widget/Info.plist"
test -x "$widget/MangaLibProgress"
xcrun lipo "$widget/MangaLibProgress" -verify_arch arm64
codesign --remove-signature "$widget/MangaLibProgress" || true
test -x "$app/MangaLib"
xcrun lipo "$app/MangaLib" -verify_arch arm64
codesign --remove-signature "$app/MangaLib" || true
cd build
zip -qr MangaLib.ipa Payload
unzip -t MangaLib.ipa
shasum -a 256 MangaLib.ipa > SHA256.txt
cat SHA256.txt

cd ..
if [ -z "$device" ]; then echo "FINAL no available iPhone simulator"; exit 0; fi
wait "$bootpid" || { tail -15 build/boot.txt; exit 1; }
xcrun simctl list devices booted | head -15
sim=build/Simulator/MangaLib.app
mkdir -p "$sim"
cp "$app"/*.png "$app"/Info.plist "$sim"/
plutil -replace CFBundleSupportedPlatforms.0 -string iPhoneSimulator "$sim/Info.plist"
xcrun --sdk iphonesimulator swiftc -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -swift-version 5 -target "$(uname -m)-apple-ios18.0-simulator" -Onone *.swift -o "$sim/MangaLib"
xcrun --sdk iphonesimulator actool build/Icons.xcassets --compile "$sim" --platform iphonesimulator --minimum-deployment-target 18.0 --target-device iphone --target-device ipad --app-icon AppIcon --alternate-app-icon MonoDark --alternate-app-icon Paper --alternate-app-icon Ember --alternate-app-icon Sun --alternate-app-icon Classic --standalone-icon-behavior all --output-partial-info-plist build/SimIcons.plist --output-format human-readable-text --warnings --notices >build/actool-sim.txt
codesign --force -s - "$sim"
xcrun simctl install "$device" "$sim"
bundle=io.github.maksim-katafalk.MangaLibApp
check_pid() {
  xcrun simctl spawn "$device" launchctl list > build/processes.txt
  awk -v pid="$1" -v identifier="$bundle" '$1==pid && index($0,identifier){seen=1} END{exit !seen}' build/processes.txt || {
    echo 'FINAL simulator process not confirmed'; grep -i MangaLib build/processes.txt || true
    xcrun simctl spawn "$device" log show --last 15s --style compact --predicate 'process == "MangaLib" and messageType == error' | tail -10 || true
    return 1
  }
}
runapp() {
  local pid
  pid=$(xcrun simctl launch "$device" "$bundle" -AppleLanguages '(ru)' -AppleLocale ru_RU | awk 'END {print $NF}')
  sleep 7
  check_pid "$pid"
  echo "FINAL launch $1 running PID $pid"
  xcrun simctl io "$device" screenshot "build/$1.png"
  xcrun simctl openurl "$device" 'mangalibapp://downloads'
  sleep 3
  check_pid "$pid"
  xcrun simctl io "$device" screenshot "build/$1-downloads.png"
  echo "FINAL URL downloads $1 same PID $pid"
}
runapp cold
xcrun simctl terminate "$device" "$bundle"
xcrun simctl ui "$device" appearance dark
runapp relaunch
cat > build/CheckUI.swift <<'SWIFTUI'
import Vision
import Foundation
for path in CommandLine.arguments.dropFirst() {
    let ocr = VNRecognizeTextRequest()
    ocr.recognitionLevel = .accurate
    ocr.recognitionLanguages = ["ru-RU","en-US"]
    do {
        try VNImageRequestHandler(url:URL(fileURLWithPath:path),options:[:]).perform([ocr])
        let lines = (ocr.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:" ").lowercased()
        let matched = ["лента","загрузки","скачанные","библиотека","история","настройки","скачать","главы","закрыть","офлайн","подборки","поиск"].filter{lines.contains($0)}
        print("FINAL screenshot",path,"UI labels",matched)
    } catch { print("OCR unavailable for",path,error.localizedDescription) }
}
SWIFTUI
xcrun swift build/CheckUI.swift build/cold.png build/cold-downloads.png build/relaunch.png build/relaunch-downloads.png
echo 'FINAL simulator smoke test finished'
