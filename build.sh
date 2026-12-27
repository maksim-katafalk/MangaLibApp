#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=build/Payload/MangaLib.app
mkdir -p "$app"
xcrun --sdk macosx swiftc -parse-as-library -DLOGIN_TESTS LoginRoute.swift -o build/LoginRouteChecks
build/LoginRouteChecks
xcrun --sdk macosx swiftc -parse-as-library -DREADER_TESTS ReaderData.swift -o build/ReaderChecks
build/ReaderChecks
xcrun --sdk macosx swiftc -parse-as-library -DSEARCH_TESTS SearchData.swift -o build/SearchChecks
build/SearchChecks
xcrun --sdk macosx swiftc -parse-as-library -DACTIVITY_TESTS ActivityData.swift -o build/ActivityChecks
build/ActivityChecks
xcrun --sdk macosx swiftc -parse-as-library -DOCR_TESTS CreditOCR.swift ReaderData.swift -o build/CreditChecks
build/CreditChecks
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos swiftc -sdk "$sdk" -swift-version 5 -parse-as-library -target arm64-apple-ios18.0 -O *.swift -o "$app/MangaLib"
cat > "$app/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MangaLib</string>
<key>CFBundleDisplayName</key><string>MangaLib</string>
<key>CFBundleName</key><string>MangaLib</string>
<key>CFBundleIdentifier</key><string>io.github.maksim-katafalk.MangaLibApp</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.4.0</string>
<key>CFBundleVersion</key><string>${GITHUB_RUN_NUMBER:-1}.${GITHUB_RUN_ATTEMPT:-1}</string>
<key>LSRequiresIPhoneOS</key><true/>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>MinimumOSVersion</key><string>18.0</string>
<key>UIBackgroundModes</key><array><string>fetch</string></array>
<key>BGTaskSchedulerPermittedIdentifiers</key><array><string>io.github.maksim-katafalk.MangaLibApp.updates</string></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
<key>CFBundleIconFiles</key><array><string>Icon60@2x.png</string><string>Icon60@3x.png</string></array>
</dict></plist>
EOF
plutil -lint "$app/Info.plist"
for scale in 2 3; do
  sips -z $((60*scale)) $((60*scale)) Icon.png --out "$app/Icon60@${scale}x.png"
done
test -x "$app/MangaLib"
xcrun lipo "$app/MangaLib" -verify_arch arm64
codesign --remove-signature "$app/MangaLib" || true
cd build
zip -qr MangaLib.ipa Payload
unzip -t MangaLib.ipa
shasum -a 256 MangaLib.ipa > SHA256.txt
cat SHA256.txt
