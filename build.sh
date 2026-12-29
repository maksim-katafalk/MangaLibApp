#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=build/Payload/MangaLib.app
widget="$app/PlugIns/MangaLibProgress.appex"
mkdir -p "$app/PlugIns" build/Progress.xcodeproj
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
xcrun --sdk macosx swiftc -parse-as-library -DSYNC_TESTS build/SyncTypes.swift ReaderData.swift ActivityData.swift SyncModel.swift -o build/SyncChecks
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
  echo 'func restoreManifest(_ data:Data) -> [SavedChapter] { var items = [SavedChapter]()'
  grep -F 'items = (try? JSONDecoder().decode([SavedChapter].self,from:data))' Background.swift
  echo 'return items }'
} > build/ProbeTypes.swift
cat > build/Probes.swift <<'SWIFT'
import SwiftUI
import Foundation

// Local doubles for network and logging only. ProgressWriter and OfflineSync are unchanged.
@MainActor final class EventLog {
    static let shared = EventLog()
    enum Area { case sync }
    func write(_ a:Area,_ message:StaticString,error:Error) {}
}
@MainActor final class Service {
    var user:Int? = 42
    var books:[Book] = []
    var warning:String?
    var online = false
    var attempts = 0
    var value = Mark(item:7,status:1,page:2,updated:nil)
    func mark(_ book:Book) async throws -> Mark { value }
    func update(_ book:Book,from:Mark,chapter:Chapter,to page:Int,item:Int,valid:()->Bool = {true}) async throws -> Mark {
        attempts += 1
        guard online else { throw URLError(.notConnectedToInternet) }
        guard valid() else { throw CancellationError() }
        value = Mark(item:item,status:1,page:page,updated:nil)
        return value
    }
}

@main enum Probes {
    @MainActor static func main() async throws {
        let d = UserDefaults.standard
        for key in ["privateReading","manualOnly","pendingPositions.v1"] { d.removeObject(forKey:key) }
        let uid = 42, origin = UUID().uuidString
        let book = Book(["media":["slug_url":"1-A","name":"A"]])!
        let second = Book(["media":["slug_url":"2-B","name":"B"]])!
        let e = Edition(id:7,order:1,volume:"1",num:"1",branch:2,team:"test")
        let when = Date(timeIntervalSince1970:100)
        let a = Visit(book:book,edition:e,page:8,date:when)
        let b = Visit(book:second,edition:e,page:2,date:when)
        let spot = Spot(7,8)
        let key = CloudSnapshot.placeKey(uid,book.id)
        let writer = ProgressWriter(), api = Service(), old = api.value
        let mark = Binding<Mark?>.constant(old)
        spot.write(key)
        writer.offer(api,book,mark,e,spot,10)
        writer.flush(api,book,mark)
        for _ in 0..<100 where writer.note == nil { try await Task.sleep(for:.milliseconds(5)) }
        precondition(writer.note != nil && api.attempts == 1)
        api.online = true
        writer.flush(api,book,mark)
        try await Task.sleep(for:.milliseconds(1350))
        await OfflineSync.shared.drain(api)
        print("AUDIT 01 reconnect: calls",api.attempts,"local",Spot.read(key)?.page ?? -1,"server",api.value.page,"queued",OfflineSync.shared.entries.count)
        OfflineSync.shared.record(uid,book,e,spot,old,10)
        await OfflineSync.shared.drain(api)
        precondition(api.value.page == 8 && OfflineSync.shared.entries.isEmpty)
        print("AUDIT 02 control offline queue delivered page",api.value.page)
        let base = CloudSnapshot(owner:uid,values:[:],history:[],places:[:],pins:[],watches:[],stats:ReadingArchive(owner:uid,data:ActivityData(),origin:origin))
        var left = base, right = base
        left.history = [a]; left.places = [book.id:spot]; left.pins = [book.id]
        right.history = [b]; right.places = [second.id:Spot(7,2)]; right.pins = [second.id]
        let sentA = try left.combined(with:base,base:base,origin:origin)
        let sentB = try right.combined(with:base,base:base,origin:origin)
        let replay = try left.combined(with:sentB,base:sentA,origin:origin)
        let serial = try right.combined(with:sentA,base:base,origin:origin)
        precondition(serial.history.count == 2 && serial.pins.count == 2)
        print("AUDIT 03 serial history/pins",serial.history.count,serial.pins.count,"stale write then sync",replay.history.count,replay.pins.count,"kept A",replay.history.contains(a))
        let saved = SavedChapter(id:UUID(),owner:uid,book:book,edition:e,leaves:[])
        let ok = try JSONEncoder().encode(saved)
        let arr = { (extra:String) in Data(("["+String(decoding:ok,as:UTF8.self)+extra+"]").utf8) }
        precondition(restoreManifest(arr("")).count == 1)
        print("AUDIT 04 manifest valid and malformed row: recovered",restoreManifest(arr(",{}")).count)
        let job = DownloadBatch(id:UUID(),owner:uid,book:book,baseline:nil,pending:[],expected:[e.id])
        let p = job.progress([])
        print("AUDIT 05 missing chapter: active",p.active,"done",p.complete,"errors",p.failed,"pending",job.pending.count,"reserved",job.ids.contains(e.id))
        let clean = try JSONEncoder().encode([a])
        let history = Data((String(String(decoding:clean,as:UTF8.self).dropLast())+",{}]").utf8)
        print("AUDIT 06 history after adding B: valid",Visit.decodeHistory(b.prepending(to:clean)).count,"one broken row",Visit.decodeHistory(b.prepending(to:history)).count)
        var trace = SwipeBuffer(origin:1)
        trace.record(.gesture(.begin,0,0,0,0),at:1)
        trace.record(.frame(.drag,1,1.008,0,0,1,2,0),at:1)
        trace.record(.gesture(.lift,100,0,100,200),at:1.049)
        trace.record(.frame(.glide,1.050,1.058,100,100,1,2,0),at:1.050)
        print("AUDIT 07 phase change 49ms drag + 1ms glide",String(decoding:trace.report(header:"test").data,as:UTF8.self).split(separator:"\n").first(where:{$0.hasPrefix("gapsOver")}) ?? "")
        var checks = 0
        for count in 1...96 {
            for gap in 2...9 {
                var rows = [[String:Any]]()
                for n in 1...count {
                    var branches = [["id":n*10,"teams":[["name":"B"]]] as [String:Any]]
                    if n % gap != 0 { branches.append(["id":n*10+1,"teams":[["name":"A"]]]) }
                    rows.append(["item_number":n,"volume":"1","number":String(n),"branches":branches])
                }
                let editions = Edition.parse(rows)
                let groups = TranslationGroup.groups(editions)
                let chosen = TranslationGroup.automatic(editions,groups:groups,preferred:"team.a")
                precondition(chosen.map(\.order) == Array(1...count))
                precondition(chosen.allSatisfy{$0.team == ($0.order % gap == 0 ? "B" : "A")})
                checks += 1
            }
        }
        print("AUDIT 08 translation fallback and order combinations passed",checks)
        let settings = Set(CloudSnapshot.limits.keys).union(CloudSnapshot.switches)
        let keys = ["reader.mode","reader.noPrefetch","reader.noBackSwipe","reader.chapterArrows","reader.background","reader.gap","reader.tapEdges","reader.counter","reader.awake","reader.startHidden"]
        print("AUDIT 09 reader settings",keys.filter{settings.contains($0)}.count,"of",keys.count)
    }
}
SWIFT
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library -DSYNC_TESTS build/SyncTypes.swift ReaderData.swift ActivityData.swift build/Probe*.swift -o build/RegressionProbes
build/RegressionProbes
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
<key>CFBundleShortVersionString</key><string>0.9.10</string>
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
<key>CFBundleShortVersionString</key><string>0.9.10</string>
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
